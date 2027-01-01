import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_editor/agent/agent_background_status_bar.dart';
import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/agent_conversation_history_dialog.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_session_manager.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_editor_widgets.dart';
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:arknights_story_player/story_editor/agent/quick_ai_setup_sheet.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/ui/story_stage.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_backend.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_config.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_dialog.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_board.dart';
import 'package:arknights_story_player/story_editor/panels/editor_import.dart';
import 'package:arknights_story_player/story_editor/panels/editor_material_cards.dart';
import 'package:arknights_story_player/story_editor/panels/editor_inspector.dart';
import 'package:arknights_story_player/story_editor/panels/editor_materials.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_script.dart';
import 'package:arknights_story_player/story_editor/workspaces/editor_stage.dart';
import 'package:arknights_story_player/story_editor/panels/editor_structure.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_materials.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_panel.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline_view.dart';

part 'workspaces/story_editor_page_widgets.dart';
part 'workspaces/story_editor_project_flows.dart';
part 'workspaces/story_editor_page_navigation.dart';
part 'workspaces/story_editor_page_project_editing.dart';
part 'workspaces/story_editor_page_command_selection.dart';

enum _EditorWorkspace { stage, board, script }

typedef _Selection = (EditorProject, int, int, int);

enum _UndoSource { manual, builtinAgent, mcp }

class _UndoEntry {
  const _UndoEntry(
    this.selection, {
    this.source = _UndoSource.manual,
    this.summary,
    this.turnId,
  });

  final _Selection selection;
  final _UndoSource source;
  final String? summary;
  final String? turnId;
}

// —— 传输控制快捷键（P0-2）：disabled 时事件继续冒泡给文本框/舞台 ——

class _TogglePlayIntent extends Intent {
  const _TogglePlayIntent();
}

class _StepStopIntent extends Intent {
  const _StepStopIntent(this.delta);
  final int delta;
}

class _StepCommandIntent extends Intent {
  const _StepCommandIntent(this.delta);
  final int delta;
}

class _GotoIntent extends Intent {
  const _GotoIntent(this.toStart);
  final bool toStart;
}

class _UndoIntent extends Intent {
  const _UndoIntent();
}

class _RedoIntent extends Intent {
  const _RedoIntent();
}

class _CopyCommandsIntent extends Intent {
  const _CopyCommandsIntent();
}

class _CutCommandsIntent extends Intent {
  const _CutCommandsIntent();
}

class _PasteCommandsIntent extends Intent {
  const _PasteCommandsIntent();
}

class _DuplicateCommandsIntent extends Intent {
  const _DuplicateCommandsIntent();
}

class _DeleteCommandsIntent extends Intent {
  const _DeleteCommandsIntent();
}

class _SelectAllCommandsIntent extends Intent {
  const _SelectAllCommandsIntent();
}

class _ContinueDialogueIntent extends Intent {
  const _ContinueDialogueIntent();
}

class _CommandPaletteIntent extends Intent {
  const _CommandPaletteIntent();
}

class _NavHistoryIntent extends Intent {
  const _NavHistoryIntent(this.delta);
  final int delta;
}

/// 快捷键动作：被焦点场景屏蔽时不消费按键，交给文本框编辑或舞台微调。
class _GuardedAction<T extends Intent> extends Action<T> {
  _GuardedAction({required this.blocked, required this.handler});

  final bool Function() blocked;
  final Object? Function(T intent) handler;

  @override
  bool isEnabled(T intent) => !blocked();

  @override
  Object? invoke(T intent) => handler(intent);
}

/// 将后台任务信息映射为底部状态条展示项。
List<AgentBackgroundBarItem> agentBackgroundBarItems(
  List<AgentBackgroundTaskInfo> tasks,
) => [
  for (final task in tasks)
    AgentBackgroundBarItem(
      projectId: task.projectId,
      projectTitle: task.projectTitle,
      state: switch (task.state) {
        AgentBackgroundTaskState.running => AgentBackgroundBarState.running,
        AgentBackgroundTaskState.awaitingConfirm =>
          AgentBackgroundBarState.awaitingConfirm,
        AgentBackgroundTaskState.completed => AgentBackgroundBarState.completed,
        AgentBackgroundTaskState.failed => AgentBackgroundBarState.failed,
      },
      statusLabel: task.statusLabel,
      conversationTitle: task.activeConversationTitle,
    ),
];

class StoryEditorPage extends StatefulWidget {
  const StoryEditorPage({
    super.key,
    required this.storage,
    required this.store,
    this.settings = const PlaybackSettings(),
    this.incoming,
    this.onPlayProject,
    this.onOpenSourceStory,
    this.sourceStoryTitle,
    this.active = true,
    this.aiSettingsRepository,
    this.chatModelAdapter,
    this.imageGenService,
    this.agentSessionStore,
    this.previewService,
    this.loreProvider,
    this.agentHostHandle,
    this.mcpHostController,
    this.onOpenMcpSettings,
    this.onOpenAiSettings,
  });
  final EditorStorage storage;
  final AssetStore store;
  final PlaybackSettings settings;
  final EditorProject? incoming;
  final Future<void> Function(EditorProject project)? onPlayProject;

  /// 派生作品跳回剧情馆查看来源剧情的回调（参数为 `derivedFrom` 路径）。
  final ValueChanged<String>? onOpenSourceStory;

  /// 把 `derivedFrom` 路径解析为来源剧情名；缺失时回退为文件名。
  final String Function(String path)? sourceStoryTitle;

  final bool active;

  final AiSettingsRepository? aiSettingsRepository;
  final ChatModelAdapter? chatModelAdapter;
  final ImageGenService? imageGenService;
  final AgentSessionStore? agentSessionStore;
  final StoryPreviewService? previewService;
  final EditorLoreProvider? loreProvider;
  final EditorAgentHostHandle? agentHostHandle;
  final EditorMcpHostController? mcpHostController;
  final VoidCallback? onOpenMcpSettings;
  final VoidCallback? onOpenAiSettings;

  @override
  State<StoryEditorPage> createState() => _StoryEditorPageState();
}

/// 跨作品共享的编辑器指令剪贴板（P0-3：支持跨分镜、跨幕、跨作品粘贴）。
List<EditCommand> _sharedCommandClipboard = const [];

class _StoryEditorPageState extends State<StoryEditorPage> {
  EditorProject? _project;
  int _scene = 0, _beat = 0, _command = -1, _formVersion = 0;
  final Set<int> _selectedCommands = {};
  int? _selectionAnchor;

  /// 显式多选态：与「当前指令」分开，轻点单行只切换当前指令，长按/勾选才进入多选。
  bool _multiSelect = false;
  bool _mobileInspectorOpen = false;
  final DraggableScrollableController _mobileInspectorController =
      DraggableScrollableController();
  final _undo = <_UndoEntry>[];
  final _redo = <_UndoEntry>[];
  final _navBack = <EditorPosition>[];
  final _navForward = <EditorPosition>[];
  final _positions = <String, EditorPosition>{};
  final List<String> _recentCommandTags = [];
  EditorPosition get _position =>
      EditorPosition(scene: _scene, beat: _beat, command: _command);
  Timer? _validationTimer;
  final _drafts = <String, EditorProject>{};
  late final EditorAgentSessionManager _agentSessionManager =
      EditorAgentSessionManager(
        bridgeFactory: _createAgentBridgeForProject,
        isProjectAgentVisible: (projectId) =>
            widget.active && _project?.id == projectId && _agentPanelOpen,
        onBackgroundEvent: _onAgentBackgroundEvent,
      );
  late final McpLiveEditorBinding _mcpBinding = McpLiveEditorBinding(
    activeProjectId: () => _project?.id,
    workspaceForProject: (projectId) =>
        _agentSessionManager.bridgeFor(projectId)?.workspace,
    liveProjectForProject: (projectId) =>
        _project?.id == projectId ? _project : _drafts[projectId],
    isBuiltinAgentActive: (projectId) =>
        _agentSessionManager.isProjectActive(projectId),
    activeContextForProject: (projectId) => _project?.id == projectId
        ? _buildAgentActiveContext()
        : const EditorActiveContext(),
    onBeforePatchApply: (projectId) {
      if (_project?.id == projectId) _commitPendingEdits();
    },
    onMaterializeTransient: _materializeTransientProject,
    onPatchApplied: _onMcpLivePatchApplied,
    onFocusTarget: _onMcpFocusTarget,
    onBackgroundProjectSaved: _onMcpBackgroundProjectSaved,
  );
  EditorAgentBridge? get _agentBridge =>
      _project == null ? null : _agentSessionManager.bridgeFor(_project!.id);
  bool _agentPanelOpen = false;
  bool _rightDockAgent = true;
  final bool _agentFollowEnabled = true;
  bool? _structureCollapsedBeforeAgent;
  double _lastLayoutWidth = 1200;
  late double? _agentPanelWidth = widget.settings.editorAgentPanelWidth;
  double _dragStartAgentW = 0;
  final Set<String> _aiHighlightedBeatRefs = <String>{};

  /// 只存在内存、尚未落盘的作品（如「体验三镜示例」），返回列表时丢弃。
  final _transientIds = <String>{};

  /// 正在执行软删除、恢复或彻底删除写盘的作品 ID；写盘期间禁止继续编辑或入队自动保存。
  final _mutatingProjectIds = <String>{};
  final _saveGenerations = <String, int>{};

  /// 尚未成功落盘的自动保存快照（含防抖计时器内及已排入写盘队列的版本）。
  final _unsavedProjects = <String, EditorProject>{};
  Timer? _saveTimer;
  Future<void> _writes = Future.value();
  EditorProject? _pending;
  (String, DateTime, EditorPosition)? _pendingPosition;
  EditorProject? _failedSave;
  String _status = '';
  bool _busy = false;
  String? _typing;
  bool _loaded = false;
  bool _playing = false, _loop = false;
  int _speed = 1;
  Set<int> _skippedCommands = const {};
  _EditorWorkspace _workspace = _EditorWorkspace.stage;
  final _stageKey = GlobalKey();
  TrackAddress? _timelineSource;
  bool _compactTimeline = false;
  late double _boardTimelineRatio = widget.settings.editorBoardTimelineRatio;
  late double? _timelinePanelWidth = widget.settings.editorTimelinePanelWidth;
  late bool _timelinePanelCollapsed =
      widget.settings.editorTimelinePanelCollapsed;
  bool _timelineBoardCollapsed = false;
  final ValueNotifier<int> _splitRevision = ValueNotifier<int>(0);
  double _dragStartBoardH = 0;
  double _dragStartPanelW = 0;
  // P1-15：结构树宽度/折叠状态只保存在页面内，窄屏改为侧边抽屉。
  static const double _structureMinWidth = 180;
  static const double _structureMaxWidth = 340;
  static const double _structureDefaultWidth = 228;
  double _structureWidth = _structureDefaultWidth;
  double _dragStartStructureW = 0;
  bool _structureCollapsed = false;
  bool _structureDrawerOpen = false;

  Future<void> _saveLayoutSettings({
    bool clearPanelWidth = false,
    bool clearAgentPanelWidth = false,
  }) {
    final current = widget.store.playbackSettings;
    return widget.store.setPlaybackSettings(
      current.copyWith(
        editorBoardTimelineRatio: _boardTimelineRatio,
        editorTimelinePanelWidth: _timelinePanelWidth,
        clearEditorTimelinePanelWidth: clearPanelWidth,
        editorTimelinePanelCollapsed: _timelinePanelCollapsed,
        editorAgentPanelWidth: _agentPanelWidth,
        clearEditorAgentPanelWidth: clearAgentPanelWidth,
      ),
    );
  }

  final _multiFormKey = GlobalKey<FormState>();

  // 触屏切换可能先移除输入框，必须在改变作品、分镜或选择集之前写回。
  void _commitPendingEdits() {
    _multiFormKey.currentState?.save();
    _scriptKey.currentState?.commitPendingEdits();
  }

  void _selectWorkspace(_EditorWorkspace target) {
    _commitPendingEdits();
    setState(() {
      _workspace = target;
      if (target != _EditorWorkspace.stage) _mobileInspectorOpen = false;
    });
  }

  void _returnToWorks() {
    _commitPendingEdits();
    _flush();
    _rememberProject(null);
    _dropTransientDrafts();
    _agentSessionManager.setFocusedProject(null);
    setState(() {
      _project = null;
      _playing = false;
      _agentPanelOpen = false;
      _mobileInspectorOpen = false;
      _workspace = _EditorWorkspace.stage;
    });
    _agentSessionManager.syncVisibility();
    _publishAgentHostTasks();
  }

  /// 记住最后打开的作品，供切回底部 Tab 或下次进入时恢复编辑态。
  void _rememberProject(String? id) {
    final current = widget.store.playbackSettings;
    if (current.editorLastProjectId == id) return;
    unawaited(
      widget.store.setPlaybackSettings(
        current.copyWith(
          editorLastProjectId: id,
          clearEditorLastProjectId: id == null,
        ),
      ),
    );
  }

  /// 丢弃从未落盘且没有后台活跃助手的临时作品，避免它出现在「本地作品」列表里。
  void _dropTransientDrafts() {
    for (final id in _transientIds.toList()) {
      if (_agentSessionManager.isProjectActive(id)) continue;
      _drafts.remove(id);
      _transientIds.remove(id);
    }
  }

  final _scriptKey = GlobalKey<EditorScriptViewState>();
  final _scriptState = ScriptWorkspaceState();
  VideoExportBackgroundController? _videoExportController;
  bool _videoExportNotified = false;
  late final _resources = EditorPreviewResources(widget.store);
  EditorProject get project => _project!;
  EditorScene get scene => project.scenes[_scene];
  StoryBeat get beat => scene.beats[_beat];
  EditCommand? get command => _command < 0 ? null : beat.commands[_command];
  _Selection get _selection => (project, _scene, _beat, _command);

  List<EditorIssue> _validationCache = const [];
  Map<(int, int, int), List<EditorIssue>> _validationByAddress = const {};
  late final Future<MediaCatalog> _mediaCatalog = _resources.pickerCatalog();

  List<EditorIssue> _issuesFor(int sceneIndex, int beatIndex, int cmdIndex) =>
      _validationByAddress[(sceneIndex, beatIndex, cmdIndex)] ?? const [];

  void _indexValidation(List<EditorIssue> issues) {
    final map = <(int, int, int), List<EditorIssue>>{};
    for (final issue in issues) {
      if (!issue.locatable) continue;
      map
          .putIfAbsent((
            issue.sceneIndex,
            issue.beatIndex,
            issue.commandIndex,
          ), () => [])
          .add(issue);
    }
    _validationByAddress = map;
  }

  void _scheduleValidation(EditorProject current) {
    _validationTimer?.cancel();
    _validationTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted && identical(_project, current)) {
        setState(() => _validateNow(current));
      }
    });
  }

  List<EditorIssue> _validateNow(EditorProject current) {
    _validationTimer?.cancel();
    final next = current.validateIssues();
    _indexValidation(next);
    return _validationCache = next;
  }

  void _refreshTimelineAvailability() {
    if (_workspace == _EditorWorkspace.board && mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _resources.mediaAvailability.addListener(_refreshTimelineAvailability);
    _agentSessionManager.addListener(_onAgentSessionManagerChanged);
    _attachAgentHostHandlers();
    widget.mcpHostController?.addListener(_onMcpHostChanged);
    widget.mcpHostController?.attachEditor(_mcpBinding);
    unawaited(_load());
    _publishAgentHostTasks();
  }

  @override
  void didUpdateWidget(StoryEditorPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.agentHostHandle != widget.agentHostHandle) {
      oldWidget.agentHostHandle?.detachHandlers(this);
      _attachAgentHostHandlers();
      _publishAgentHostTasks();
    }
    if (oldWidget.mcpHostController != widget.mcpHostController) {
      oldWidget.mcpHostController?.removeListener(_onMcpHostChanged);
      oldWidget.mcpHostController?.detachEditor(_mcpBinding);
      widget.mcpHostController?.addListener(_onMcpHostChanged);
      widget.mcpHostController?.attachEditor(_mcpBinding);
    }
    if (oldWidget.active && !widget.active) {
      _commitPendingEdits();
      _flush();
      _rememberProject(_project?.id);
      if (_playing) {
        setState(() => _playing = false);
      }
      _agentSessionManager.syncVisibility();
      _publishAgentHostTasks();
    }
    if (!oldWidget.active && widget.active) {
      if (_project == null) {
        final lastId = widget.store.playbackSettings.editorLastProjectId;
        final draft = lastId == null ? null : _drafts[lastId];
        if (draft != null && draft.deletedAt == null) _open(draft);
      } else {
        unawaited(_agentSessionManager.refreshAiSettings());
      }
      _agentSessionManager.syncVisibility();
      _publishAgentHostTasks();
    }
    if (oldWidget.settings.editorBoardTimelineRatio !=
        widget.settings.editorBoardTimelineRatio) {
      _boardTimelineRatio = widget.settings.editorBoardTimelineRatio;
    }
    if (oldWidget.settings.editorTimelinePanelWidth !=
        widget.settings.editorTimelinePanelWidth) {
      _timelinePanelWidth = widget.settings.editorTimelinePanelWidth;
    }
    if (oldWidget.settings.editorTimelinePanelCollapsed !=
        widget.settings.editorTimelinePanelCollapsed) {
      _timelinePanelCollapsed = widget.settings.editorTimelinePanelCollapsed;
    }
    if (oldWidget.settings.editorAgentPanelWidth !=
        widget.settings.editorAgentPanelWidth) {
      _agentPanelWidth = widget.settings.editorAgentPanelWidth;
    }
    final incoming = widget.incoming;
    if (incoming != null && incoming != oldWidget.incoming) {
      _open(incoming, save: true);
    }
  }

  Future<void> _load() async {
    try {
      final list = await widget.storage.list();
      if (!mounted) return;
      final now = DateTime.now();
      final kept = <EditorProject>[];
      for (final draft in list) {
        final deletedAt = draft.deletedAt;
        if (deletedAt != null &&
            now.difference(deletedAt) >= const Duration(days: 30)) {
          final storage = widget.storage;
          final sessionStore = widget.agentSessionStore;
          final mcpController = widget.mcpHostController;
          unawaited(() async {
            try {
              await mcpController?.prepareForProjectDeletion(draft.id);
              await storage.delete(draft.id);
              if (sessionStore != null) {
                await sessionStore.deleteForProject(draft.id);
              }
              await mcpController?.handleProjectDeleted(draft.id);
            } catch (_) {
              mcpController?.cancelProjectDeletion(draft.id);
            }
          }());
        } else {
          kept.add(draft);
        }
      }
      setState(() {
        _drafts.addEntries(kept.map((p) => MapEntry(p.id, p)));
        _loaded = true;
      });
      if (_project != null) return;
      final next = widget.incoming;
      if (next != null) _open(next, save: widget.incoming != null);
    } catch (e) {
      if (!mounted || _project != null) return;
      setState(() => _loaded = true);
      if (widget.incoming != null) _open(widget.incoming!, save: false);
      _message('暂时无法读取本地作品，请新建或导入作品');
    }
  }

  void _message(String text) {
    if (mounted) {
      AkToast.show(context, text);
    }
  }

  void _toast(String text) => _message(text);

  void _open(
    EditorProject next, {
    bool save = false,
    bool transient = false,
    bool openAgentPanel = false,
  }) {
    if (_project?.id == next.id) {
      final W = _lastLayoutWidth;
      final desktopFocus = W >= 1040 && W < 1440;
      setState(() {
        if (openAgentPanel && !_agentPanelOpen) {
          if (desktopFocus) {
            _structureCollapsedBeforeAgent = _structureCollapsed;
            _structureCollapsed = true;
            _rightDockAgent = true;
            _structureDrawerOpen = false;
          }
          _agentPanelOpen = true;
        }
      });
      _agentSessionManager.setFocusedProject(next.id);
      if (openAgentPanel) {
        _agentSessionManager.dismissNotice(next.id);
      }
      _agentSessionManager.syncVisibility();
      _publishAgentHostTasks();
      return;
    }
    _commitPendingEdits();
    _flush();
    // 始终优先采用草稿表中的最新版本，避免目录卡片旧引用覆盖后台补丁。
    final effectiveNext = save ? next : (_drafts[next.id] ?? next);
    // P1-4：重开作品恢复上次停留的幕/分镜/指令位置。
    final pos = _positions[effectiveNext.id] ?? effectiveNext.lastPosition;
    var s = 0, b = 0, c = -1;
    if (pos != null && effectiveNext.scenes.isNotEmpty) {
      s = pos.scene.clamp(0, effectiveNext.scenes.length - 1);
      final beats = effectiveNext.scenes[s].beats;
      if (beats.isNotEmpty) {
        b = pos.beat.clamp(0, beats.length - 1);
        final cmds = beats[b].commands;
        c = pos.command < 0 || cmds.isEmpty
            ? -1
            : pos.command.clamp(0, cmds.length - 1);
      }
    }
    final shouldOpenAgent =
        openAgentPanel ||
        _agentSessionManager.isProjectActive(effectiveNext.id);
    final W = _lastLayoutWidth;
    final desktopFocus = W >= 1040 && W < 1440;
    setState(() {
      _restore((effectiveNext, s, b, c));
      _scriptState.syncProject(effectiveNext);
      _drafts[effectiveNext.id] = effectiveNext;
      _undo.clear();
      _redo.clear();
      _aiHighlightedBeatRefs.clear();
      _structureCollapsedBeforeAgent = null;
      _structureDrawerOpen = false;
      _navBack.clear();
      _navForward.clear();
      _workspace = _EditorWorkspace.stage;
      _validationCache = const [];
      _validationByAddress = const {};
      _status = save ? '待保存' : '本地草稿';
      if (shouldOpenAgent) {
        if (desktopFocus) {
          _structureCollapsedBeforeAgent = _structureCollapsed;
          _structureCollapsed = true;
          _rightDockAgent = true;
        }
        _agentPanelOpen = true;
      } else {
        _agentPanelOpen = false;
      }
    });
    if (save) {
      _queueSave(effectiveNext);
    } else if (transient) {
      _transientIds.add(effectiveNext.id);
    } else {
      _transientIds.remove(effectiveNext.id);
    }
    _scheduleValidation(effectiveNext);
    _agentSessionManager.acquire(
      effectiveNext,
      clearNoticeOnAcquire: openAgentPanel,
    );
    _agentSessionManager.syncVisibility();
    _publishAgentHostTasks();
  }

  void _restore(_Selection value) {
    _project = value.$1;
    _timelineSource = null;
    _scene = value.$2;
    _beat = value.$3;
    _command = value.$4;
    _selectedCommands
      ..clear()
      ..addAll(_command >= 0 ? [_command] : const []);
    _selectionAnchor = _command >= 0 ? _command : null;
    _multiSelect = false;
    _formVersion++;
    _typing = null;
    _playing = false;
  }

  bool _isProjectMutating(String? id) =>
      id != null && _mutatingProjectIds.contains(id);

  int get _assetLimit => widget.settings.editorAssetLimitBytes;

  void _change(
    EditorProject next, {
    int? sceneIndex,
    int? beatIndex,
    int? selected,
    Set<int>? selectedSet,
    String? typing,
    TrackAddress? timelineSource,
  }) {
    if (_isProjectMutating(next.id) || _isProjectMutating(_project?.id)) {
      return;
    }
    // 时间轴拖入、最近素材等入口可能在选择文件后才实际加入作品。
    if (!identical(next.assets, project.assets) &&
        next.assetBytes > _assetLimit &&
        next.assetBytes > project.assetBytes) {
      _toast(assetLimitMessage(_assetLimit));
      return;
    }
    if (typing == null || _typing != typing) {
      _undo.add(_UndoEntry(_selection));
      if (_undo.length > 60) _undo.removeAt(0);
    }
    _aiHighlightedBeatRefs.clear();
    _redo.clear();
    final targetScene = sceneIndex ?? _scene;
    final targetBeat = beatIndex ?? _beat;
    final targetCmd = selected ?? _command;
    final selectionChanged =
        targetScene != _scene || targetBeat != _beat || targetCmd != _command;
    setState(() {
      _project = next;
      _timelineSource = timelineSource;
      _scene = targetScene;
      _beat = targetBeat;
      _command = targetCmd;
      if (selectedSet != null) {
        _selectedCommands
          ..clear()
          ..addAll(selectedSet);
      } else if (selected != null || sceneIndex != null || beatIndex != null) {
        _selectedCommands
          ..clear()
          ..addAll(targetCmd >= 0 ? [targetCmd] : const []);
        _selectionAnchor = targetCmd >= 0 ? targetCmd : null;
        _multiSelect = false;
      } else {
        final len = next.scenes[targetScene].beats[targetBeat].commands.length;
        _selectedCommands.removeWhere((i) => i < 0 || i >= len);
        if (_command >= len) _command = len - 1;
      }
      if (typing == null || selectionChanged) _formVersion++;
      _typing = typing;
      final nextLen =
          next.scenes[targetScene].beats[targetBeat].commands.length;
      if (_command < 0 || _command >= nextLen) {
        _mobileInspectorOpen = false;
      }
    });
    _agentBridge?.clearHighlights();
    _agentBridge?.syncManualProject(next);
    widget.mcpHostController?.syncManualProject(next);
    if (next.title != _drafts[next.id]?.title) {
      _agentSessionManager.updateProjectTitle(next.id, next.title);
    }
    _queueSave(next);
    _scheduleValidation(next);
  }

  void _history({required bool redo}) {
    if (_isProjectMutating(_project?.id)) return;
    if (_agentBridge?.isRunning ?? false) {
      _agentBridge!.stop();
      _message(redo ? '已暂停助手并重做下一步' : '已暂停助手并撤回上一步');
    }
    _multiFormKey.currentState?.save();
    final from = redo ? _redo : _undo;
    final to = redo ? _undo : _redo;
    if (from.isEmpty) return;
    final entry = from.removeLast();
    to.add(
      _UndoEntry(
        _selection,
        source: entry.source,
        summary: entry.summary,
        turnId: entry.turnId,
      ),
    );
    _aiHighlightedBeatRefs.clear();
    _agentBridge?.clearHighlights();
    _scriptState.clearUndoHint();
    setState(() => _restore(entry.selection));
    _agentBridge?.syncManualProject(project);
    widget.mcpHostController?.syncManualProject(project);
    _queueSave(project);
    _scheduleValidation(project);
  }

  void _queueSave(EditorProject next, {bool updatePosition = true}) {
    if (_isProjectMutating(next.id)) return;
    if (_pending != null && _pending!.id != next.id) {
      _flush();
    }
    _transientIds.remove(next.id);
    if (updatePosition && next.id == _project?.id) {
      _positions[next.id] = _position;
    }
    _drafts[next.id] = next;
    _saveGenerations.update(
      next.id,
      (generation) => generation + 1,
      ifAbsent: () => 1,
    );
    _unsavedProjects[next.id] = next;
    _pending = next;
    if (next.id == _project?.id) {
      _status = '待保存';
    }
    _saveTimer?.cancel();
    _failedSave = null;
    _saveTimer = Timer(const Duration(milliseconds: 450), _flush);
  }

  void _flush() {
    _saveTimer?.cancel();
    final snapshot = _pending;
    final generation = snapshot == null ? null : _saveGenerations[snapshot.id];
    final navigation = _pendingPosition;
    _pendingPosition = null;
    if (snapshot == null && navigation != null) {
      final (id, revision, position) = navigation;
      final storage = widget.storage;
      _writes = _writes.then((_) async {
        try {
          await storage.savePosition(id, revision, position);
        } catch (_) {
          // 导航位置可从上次完整草稿恢复，失败不影响内容保存。
        }
      });
      return;
    }
    final position = _positions[snapshot?.id];
    final stored = snapshot?.copyWith(
      lastPosition: position,
      updatedAt: snapshot.updatedAt,
    );
    _pending = null;
    if (snapshot == null || stored == null) return;
    final storage = widget.storage;
    _writes = _writes.then((_) async {
      // 删除/恢复等操作已接管或已有更新代数时，跳过旧自动保存，避免覆盖删除标记。
      if (_mutatingProjectIds.contains(snapshot.id) ||
          _saveGenerations[snapshot.id] != generation) {
        return;
      }
      try {
        await storage.save(stored);
        if (_saveGenerations[snapshot.id] == generation) {
          _unsavedProjects.remove(snapshot.id);
        }
        if (mounted && identical(_project, snapshot)) {
          final now = DateTime.now();
          setState(
            () => _status =
                '已保存 '
                '${now.hour.toString().padLeft(2, '0')}:'
                '${now.minute.toString().padLeft(2, '0')}',
          );
        }
      } catch (e) {
        // 已排队的新版本会接替失败快照，不能让旧版本回到待保存队列。
        if (_saveGenerations[snapshot.id] != generation) return;
        if (mounted && identical(_project, snapshot)) {
          setState(() {
            _status = '保存失败';
            _failedSave = snapshot;
          });
        }
        if (identical(_pending, null)) _pending = snapshot;
        _message(
          e is FormatException ? e.message.toString() : '保存失败，请检查存储空间后重试',
        );
      }
    });
  }

  void _retrySave() {
    final failed = _failedSave ?? _pending ?? _project;
    if (failed == null) return;
    _queueSave(failed);
    _flush();
  }

  @override
  void dispose() {
    widget.mcpHostController?.removeListener(_onMcpHostChanged);
    widget.mcpHostController?.detachEditor(_mcpBinding);
    widget.agentHostHandle?.detachHandlers(this);
    _agentSessionManager.removeListener(_onAgentSessionManagerChanged);
    _agentSessionManager.dispose();
    _videoExportController?.removeListener(_onVideoExportBackgroundChanged);
    _videoExportController?.cancelToken.cancel();
    _flush();
    _validationTimer?.cancel();
    _splitRevision.dispose();
    _mobileInspectorController.dispose();
    _scriptState.dispose();
    _resources.dispose();
    super.dispose();
  }

  void _attachVideoExportController(
    VideoExportBackgroundController controller,
  ) {
    _videoExportController?.removeListener(_onVideoExportBackgroundChanged);
    _videoExportController = controller;
    _videoExportNotified = false;
    controller.addListener(_onVideoExportBackgroundChanged);
    if (mounted) setState(() {});
  }

  void _onVideoExportBackgroundChanged() {
    final ctrl = _videoExportController;
    if (ctrl == null || !mounted) return;
    if (ctrl.minimized && ctrl.hasFinished && !_videoExportNotified) {
      _videoExportNotified = true;
      if (ctrl.succeeded) {
        final msg = ctrl.batchResult != null
            ? '批量视频导出完成（${ctrl.batchResult!.items.length} 个文件）'
            : '视频导出完成：「${ctrl.projectTitle}」';
        AkToast.show(
          context,
          msg,
          tone: AkToastTone.success,
          actionLabel: '查看结果',
          onAction: _recallVideoExportDialog,
          duration: const Duration(seconds: 6),
        );
      } else if (ctrl.error != null) {
        AkToast.show(
          context,
          '视频导出失败：${ctrl.error}',
          tone: AkToastTone.danger,
          actionLabel: '查看并重试',
          onAction: _recallVideoExportDialog,
          duration: const Duration(seconds: 6),
        );
      }
    }
    setState(() {});
  }

  void _dismissVideoExportBar() {
    final ctrl = _videoExportController;
    if (ctrl == null) return;
    ctrl.removeListener(_onVideoExportBackgroundChanged);
    if (ctrl.exporting) {
      ctrl.requestCancel();
    }
    setState(() => _videoExportController = null);
  }

  Widget _buildBackgroundExportBar() {
    final ctrl = _videoExportController!;
    final c = AkControlTheme.colorsOf(context);
    final p = ctrl.progress;
    final fraction = (p?.fraction ?? 0.0).clamp(0.0, 1.0);
    final pct = '${(fraction * 100).round()}%';
    final remaining = p?.estimatedRemaining;
    final remainingText = remaining == null
        ? ''
        : remaining.inSeconds < 60
        ? '剩余约 ${remaining.inSeconds} 秒'
        : '剩余约 ${remaining.inMinutes} 分 ${(remaining.inSeconds % 60).toString().padLeft(2, '0')} 秒';

    final statusColor = ctrl.error != null
        ? c.danger
        : ctrl.succeeded
        ? c.success
        : c.accent;
    final headline = ctrl.exporting
        ? (p?.label ?? '正在后台导出视频…')
        : ctrl.cancelled
        ? '已取消视频导出'
        : ctrl.error != null
        ? '视频导出失败（点击重试）'
        : (ctrl.batchResult != null
              ? '批量导出完成（${ctrl.batchResult!.items.length} 个文件）'
              : '视频导出完成（点击查看）');

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _recallVideoExportDialog,
      child: Container(
        key: const ValueKey('background-video-export-bar'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: c.bgSurface2,
          border: Border(top: BorderSide(color: statusColor, width: 2)),
        ),
        child: Row(
          children: [
            if (ctrl.exporting)
              const AkSpinner(size: 14)
            else
              Icon(
                ctrl.error != null
                    ? Icons.error_outline
                    : ctrl.cancelled
                    ? Icons.cancel_outlined
                    : Icons.check_circle_outline,
                size: 16,
                color: statusColor,
              ),
            const SizedBox(width: 8),
            if (p != null && p.totalPresets > 1) ...[
              AkTag(
                '预设 ${p.presetIndex}/${p.totalPresets}',
                tone: AkTagTone.subtle,
              ),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: AkTypography.sans,
                            fontSize: AkTypography.xs,
                            fontWeight: FontWeight.w600,
                            color: c.fg,
                          ),
                        ),
                      ),
                      if (ctrl.exporting && remainingText.isNotEmpty) ...[
                        const SizedBox(width: 8),
                        Text(
                          remainingText,
                          style: AkTypography.tabular.copyWith(
                            fontSize: AkTypography.overline,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (ctrl.exporting) ...[
                    const SizedBox(height: 4),
                    AkProgress(value: fraction, height: 3),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (ctrl.exporting) ...[
              Text(
                pct,
                style: AkTypography.tabular.copyWith(
                  fontSize: AkTypography.xs,
                  fontWeight: FontWeight.w700,
                  color: c.accent,
                ),
              ),
              const SizedBox(width: 8),
              AkButton(
                size: AkControlSize.xs,
                variant: AkButtonVariant.ghost,
                onPressed: ctrl.cancelling ? null : ctrl.requestCancel,
                label: ctrl.cancelling ? '取消中…' : '取消',
              ),
            ] else ...[
              AkButton(
                size: AkControlSize.xs,
                variant: AkButtonVariant.standard,
                onPressed: _recallVideoExportDialog,
                label: ctrl.error != null ? '查看/重试' : '查看结果',
              ),
              const SizedBox(width: 4),
              AkIconButton(
                tooltip: '关闭提示条',
                size: AkControlSize.xs,
                icon: Icons.close,
                onPressed: _dismissVideoExportBar,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 处理拖动前序分镜继承对象时的轻量二选一（P0-4）。

  Future<void> _exportScriptFormat(String format) async {
    _commitPendingEdits();
    final content = switch (format) {
      'csv' => exportScriptCsv(project),
      'srt' => exportScriptSrt(project),
      _ => exportScriptTxt(project),
    };
    try {
      await widget.storage.exportFile(
        project.title,
        format,
        Uint8List.fromList(utf8.encode(content)),
      );
      if (mounted) {
        _toast('已导出 ${format.toUpperCase()} 台本');
      }
    } catch (_) {
      _toast('导出失败，请检查存储空间后重试');
    }
  }

  /// 全局搜索弹窗（S-09：支持前缀过滤、150ms 防抖、总数提示、键盘 ↑/↓/Enter 与保留当前工作区跳转）。
  Future<void> _openGlobalSearch() async {
    final hit = await showAkDialog<EditorSearchHit>(
      context: context,
      builder: (_) => _GlobalSearchDialog(project: project),
    );
    if (!mounted || hit == null) return;
    final size = MediaQuery.sizeOf(context);
    final isCompact =
        size.width < 960 && !(size.width >= 580 && size.height < 530);
    String? switchNotice;
    _EditorWorkspace? targetWorkspace;
    if (isCompact &&
        _workspace == _EditorWorkspace.board &&
        hit.commandIndex >= 0) {
      targetWorkspace = _EditorWorkspace.stage;
      switchNotice = '已切换到演出台以定位该指令';
    } else if (_workspace == _EditorWorkspace.script && hit.commandIndex >= 0) {
      final cmd = project
          .scenes[hit.sceneIndex]
          .beats[hit.beatIndex]
          .commands[hit.commandIndex];
      if (cmd.tag != 'dialogue' && cmd.tag != 'subtitle') {
        targetWorkspace = _EditorWorkspace.stage;
        switchNotice = '该指令不在剧本台中，已切换到演出台';
      }
    }
    _navigateTo(
      hit.sceneIndex,
      hit.beatIndex,
      commandIndex: hit.commandIndex,
      workspace: targetWorkspace,
    );
    if (switchNotice != null) {
      _toast(switchNotice);
    }
  }

  /// 命令面板（P0-3 / S-09：Ctrl+K 快捷执行编辑、切换与导出操作，按上下文置灰不可用条目）。
  Future<void> _openCommandPalette() async {
    final hasBeatCommands = beat.commands.isNotEmpty;
    final hasSelection = _effectiveSelectedSorted().isNotEmpty;
    final hasClipboard = _sharedCommandClipboard.isNotEmpty;
    final hasAnyBeat = project.beatCount > 0;
    final actions =
        <({String label, String hint, bool enabled, VoidCallback run})>[
          (
            label: '切换到演出台',
            hint: '工作区',
            enabled: _workspace != _EditorWorkspace.stage,
            run: () => _selectWorkspace(_EditorWorkspace.stage),
          ),
          (
            label: '切换到编排台（故事板）',
            hint: '工作区',
            enabled: _workspace != _EditorWorkspace.board,
            run: () => _selectWorkspace(_EditorWorkspace.board),
          ),
          (
            label: '切换到剧本台（对白表格）',
            hint: '工作区',
            enabled: _workspace != _EditorWorkspace.script,
            run: () => _selectWorkspace(_EditorWorkspace.script),
          ),
          (label: '全局搜索', hint: '导航', enabled: true, run: _openGlobalSearch),
          (
            label: '添加演出指令',
            hint: '编辑',
            enabled: true,
            run: _showCommandChooser,
          ),
          (
            label: '新建分镜',
            hint: '结构',
            enabled: true,
            run: () => _beatAction('add'),
          ),
          (
            label: '新建幕',
            hint: '结构',
            enabled: true,
            run: () => _sceneAction('add'),
          ),
          (
            label: '全选当前分镜指令',
            hint: 'Ctrl+A',
            enabled: hasBeatCommands,
            run: _selectAllCommands,
          ),
          (
            label: '反选当前分镜指令',
            hint: '选择集',
            enabled: hasBeatCommands,
            run: _invertCommandSelection,
          ),
          (
            label: '复制选中指令',
            hint: 'Ctrl+C',
            enabled: hasSelection,
            run: () => _copySelectedCommands(),
          ),
          (
            label: '剪切选中指令',
            hint: 'Ctrl+X',
            enabled: hasSelection,
            run: () => _copySelectedCommands(cut: true),
          ),
          (
            label: '粘贴指令到播放头后',
            hint: 'Ctrl+V',
            enabled: hasClipboard,
            run: _pasteClipboardCommands,
          ),
          (
            label: '快速副本（选中指令）',
            hint: 'Ctrl+D',
            enabled: hasSelection,
            run: _duplicateSelectedCommands,
          ),
          (
            label: '删除选中指令',
            hint: 'Delete',
            enabled: hasSelection,
            run: _deleteSelectedCommands,
          ),
          (
            label: '标记当前分镜',
            hint: '标记',
            enabled: true,
            run: () => _markBeat(_scene, _beat),
          ),
          (
            label: '全屏试播：仅当前分镜',
            hint: '试播',
            enabled: hasAnyBeat,
            run: () => _preview(EditorPreviewRange.beat),
          ),
          (
            label: '全屏试播：从当前分镜开始',
            hint: '试播',
            enabled: hasAnyBeat,
            run: () => _preview(EditorPreviewRange.fromBeat),
          ),
          (
            label: '全屏试播：从头播放',
            hint: '试播',
            enabled: hasAnyBeat,
            run: () => _preview(EditorPreviewRange.full),
          ),
          (
            label: '导出 TXT 台本',
            hint: '台本',
            enabled: true,
            run: () => _exportScriptFormat('txt'),
          ),
          (
            label: '导出 CSV 台本',
            hint: '台本',
            enabled: true,
            run: () => _exportScriptFormat('csv'),
          ),
          (
            label: '导出 SRT 字幕',
            hint: '台本',
            enabled: true,
            run: () => _exportScriptFormat('srt'),
          ),
          (label: '作品素材管理', hint: '素材', enabled: true, run: _assets),
          (
            label: '作品校验检查',
            hint: '检查',
            enabled: true,
            run: _checkProjectIssues,
          ),
        ];
    final controller = TextEditingController();
    final chosen = await showAkDialog<VoidCallback>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, setDialogState) {
          final q = controller.text.trim().toLowerCase();
          final filtered = [
            for (final a in actions)
              if (q.isEmpty ||
                  a.label.toLowerCase().contains(q) ||
                  a.hint.toLowerCase().contains(q))
                a,
          ];
          return AkDialog(
            title: '命令面板',
            size: AkDialogSize.md,
            content: SizedBox(
              height: math.min(380, MediaQuery.sizeOf(context).height - 200),
              child: Column(
                children: [
                  AkInput(
                    key: const ValueKey('command-palette-input'),
                    controller: controller,
                    autofocus: true,
                    compact: true,
                    prefixIcon: Icons.terminal,
                    hintText: '输入命令名称或快捷键…',
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      itemCount: filtered.length,
                      itemBuilder: (_, i) {
                        final item = filtered[i];
                        return AkListItem(
                          dense: true,
                          enabled: item.enabled,
                          title: Text(item.label),
                          trailing: AkTag(
                            item.enabled ? item.hint : '不可用',
                            tone: AkTagTone.subtle,
                          ),
                          onTap: item.enabled
                              ? () => Navigator.pop(dialog, item.run)
                              : null,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              AkButton(
                onPressed: () => Navigator.pop(dialog),
                label: '关闭',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
              ),
            ],
          );
        },
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    if (!mounted || chosen == null) return;
    chosen();
  }

  Future<void> _checkProjectIssues() async {
    final issues = _validateNow(project);
    final outcome = await _issues(
      issues.isEmpty ? [const EditorIssue('没有发现结构问题。')] : issues,
      title: '作品检查',
    );
    if (outcome.goto != null) _gotoIssue(outcome.goto!);
  }

  void _stepStop(int delta) {
    if (_beatLength == 0) return;
    final stops = _stopIndexes();
    final candidates = delta < 0
        ? stops.where((s) => s < _command)
        : stops.where((s) => s > _command);
    _selectCommand(
      delta < 0
          ? candidates.lastOrNull ?? 0
          : candidates.firstOrNull ?? _beatLength - 1,
    );
  }

  void _stepCommand(int delta) =>
      _selectCommand(_command < 0 && delta > 0 ? 0 : _command + delta);

  void _togglePlay() {
    if (_beatLength == 0 || _busy) return;
    setState(() => _playing = !_playing);
  }

  void _onPlayhead(int index) => setState(() {
    if (index >= 0 && index < _beatLength) {
      _command = index;
    }
  });

  Future<void> _sceneAction(String action) async {
    _commitPendingEdits();
    final original = project;
    if (action == 'add' || action == 'rename') {
      final name = await _title(
        action == 'add' ? '新建幕' : '重命名幕',
        action == 'add' ? '第 ${project.scenes.length + 1} 幕' : scene.title,
      );
      if (!mounted || name == null || !identical(original, project)) return;
      if (action == 'add') {
        _change(
          project.copyWith(
            scenes: [
              ...project.scenes,
              EditorScene(name, const [StoryBeat('分镜 1')]),
            ],
          ),
          sceneIndex: project.scenes.length,
          beatIndex: 0,
          selected: -1,
        );
      } else {
        _change(_withScene(scene.copyWith(title: name)));
      }
      return;
    }
    final scenes = [...project.scenes];
    if (action == 'delete') {
      if (scenes.length == 1) return;
      scenes.removeAt(_scene);
      _change(
        project.copyWith(scenes: scenes),
        sceneIndex: math.min(_scene, scenes.length - 1),
        beatIndex: 0,
        selected: -1,
      );
    } else {
      final target = _scene + (action == 'up' ? -1 : 1);
      if (target < 0 || target >= scenes.length) return;
      scenes.insert(target, scenes.removeAt(_scene));
      _change(project.copyWith(scenes: scenes), sceneIndex: target);
    }
  }

  Future<void> _beatAction(String action) async {
    _commitPendingEdits();
    final beats = [...scene.beats];
    if (action == 'add' || action == 'duplicate') {
      final index = _beat + 1;
      beats.insert(
        index,
        action == 'add'
            ? StoryBeat('分镜 ${beats.length + 1}')
            : beat.copyWith(
                title: '${beat.title} 副本'.characters.take(120).toString(),
              ),
      );
      _change(
        _withScene(scene.copyWith(beats: beats)),
        beatIndex: index,
        selected: -1,
      );
    } else if (action == 'rename') {
      final original = project;
      final name = await _title('重命名分镜', beat.title);
      if (mounted && name != null && identical(original, project)) {
        _change(_withBeat(beat.copyWith(title: name)));
      }
    } else if (action == 'delete') {
      if (beats.length == 1) return;
      beats.removeAt(_beat);
      _change(
        _withScene(scene.copyWith(beats: beats)),
        beatIndex: math.min(_beat, beats.length - 1),
        selected: -1,
      );
    } else {
      final target = _beat + (action == 'up' ? -1 : 1);
      if (target < 0 || target >= beats.length) return;
      beats.insert(target, beats.removeAt(_beat));
      _change(_withScene(scene.copyWith(beats: beats)), beatIndex: target);
    }
  }

  void _recordRecentCommand(String tag) {
    if (!editorFields.containsKey(tag)) return;
    _recentCommandTags.remove(tag);
    _recentCommandTags.insert(0, tag);
    if (_recentCommandTags.length > 8) {
      _recentCommandTags.removeRange(8, _recentCommandTags.length);
    }
  }

  Future<void> _showCommandChooser({int? insertAt}) async {
    final tag = await showAkDialog<String>(
      context: context,
      builder: (_) => _CommandChooserDialog(
        insertAt: insertAt,
        recentTags: List.unmodifiable(_recentCommandTags),
      ),
    );
    if (!mounted || tag == null) return;
    _addCommandAt(tag, insertAt);
  }

  void _addCommandAt(String tag, int? index) {
    _commitPendingEdits();
    final definition = editorFields[tag];
    if (definition == null) return;
    _recordRecentCommand(tag);
    final next = EditCommand(tag, {
      for (final field in definition.$2)
        if (field.initial.isNotEmpty) field.key: field.initial,
    });
    final commands = [...beat.commands];
    final target = index == null
        ? commands.length
        : index.clamp(0, commands.length);
    commands.insert(target, next);
    _change(_withCommands(commands), selected: target);
    if (_lastLayoutWidth < 960 && _workspace == _EditorWorkspace.stage) {
      setState(() => _mobileInspectorOpen = true);
    }
  }

  Future<void> _insertCommand(int index) =>
      _showCommandChooser(insertAt: index + 1);

  bool _continueDialogue() {
    final beat = this.beat;
    if (_command < 0 ||
        _command >= beat.commands.length ||
        beat.commands[_command].tag != 'dialogue') {
      return false;
    }
    final previousDialogue = beat.commands
        .take(_command + 1)
        .where((command) => command.tag == 'dialogue')
        .lastOrNull;
    final commands = [...beat.commands];
    final index = _command + 1;
    final speaker = previousDialogue?.value('name') ?? '';
    commands.insert(
      index,
      EditCommand('dialogue', {if (speaker.isNotEmpty) 'name': speaker}),
    );
    _change(
      _withCommands(commands),
      selected: index,
      selectedSet: {index},
      typing: 'text',
    );
    return true;
  }

  void _updateCommand(
    Map<String, String> values, {
    String? typing,
    EditorAsset? asset,
  }) {
    final current = command;
    if (current == null || current.raw != null) return;
    var next = _withCommands(
      [...beat.commands]..[_command] = current.withArgs(values),
    );
    if (asset != null) {
      next = next.copyWith(assets: {...next.assets, asset.key: asset});
    }
    _change(next, typing: typing);
  }

  void _commandAction(int index, String action) {
    if (action == 'edit') {
      if (index != _command) _selectCommand(index);
      _openMobileInspectorSheet();
      return;
    }
    if (action == 'insert') {
      _insertCommand(index);
      return;
    }
    final list = [...beat.commands];
    if (action == 'delete') {
      list.removeAt(index);
      _change(_withCommands(list), selected: -1);
    } else if (action == 'duplicate') {
      list.insert(index + 1, list[index]);
      _change(_withCommands(list), selected: index + 1);
    } else {
      final target = index + (action == 'up' ? -1 : 1);
      if (target < 0 || target >= list.length) return;
      list.insert(target, list.removeAt(index));
      _change(_withCommands(list), selected: target);
    }
  }

  Future<void> _pick(EditorField field) async {
    final address = (project.id, _scene, _beat, _command, _formVersion);
    final result = await showAkDialog<(String, EditorAsset?)>(
      context: context,
      builder: (_) => EditorMaterialPicker(
        field: field,
        current: command!.value(field.key),
        resources: _resources,
        assets: project.assets,
        embeddedBytes: project.embeddedPrtsBytes,
        storage: widget.storage,
      ),
    );
    if (!mounted ||
        result == null ||
        address != (project.id, _scene, _beat, _command, _formVersion)) {
      return;
    }
    _updateCommand({field.key: result.$1}, asset: result.$2);
  }

  Future<void> _preview(EditorPreviewRange mode) async {
    if (_busy) return;
    _commitPendingEdits();
    setState(() => _busy = true);
    PreparedStage? prepared;
    Timer? autoTimer;
    Completer<void>? autoWaiter;
    void cancelAutoWait() {
      autoTimer?.cancel();
      autoTimer = null;
      final waiter = autoWaiter;
      autoWaiter = null;
      if (waiter != null && !waiter.isCompleted) waiter.complete();
    }

    try {
      final current = project;
      final compiled = current.compile();
      final range = compiled.ranges[(_scene, _beat)]!;
      final start = mode == EditorPreviewRange.full ? 0 : range.$1;
      final end = mode == EditorPreviewRange.beat
          ? range.$2
          : compiled.script.commands.length;
      prepared = await _resources.prepare(
        current,
        compiled,
        end: end,
        audible: true,
        settings: widget.settings,
        active: () => mounted,
      );
      if (!mounted) return;
      final stage = prepared;
      final reached = await stage.engine.rebuildBefore(
        start,
        resumeAudio: true,
      );
      if (!mounted) return;
      if (!reached) throw StateError('无法从当前分镜开始播放');
      final warningIssues = previewIssues(
        compiled: compiled,
        validated: _validateNow(current),
        warnings: stage.warnings,
        liveWarnings: stage.engine.warnings,
      );
      var autoPlay = true;
      var stopped = false;
      var speed = 1.0;
      var muted = false;
      Duration currentWaitDuration() => Duration(
        milliseconds: ((widget.settings.autoDelay * 1000) / speed)
            .round()
            .clamp(100, 60000),
      );
      Future<void> runAutoPlay() async {
        while (!stopped && autoPlay && !stage.engine.finished && mounted) {
          await stage.engine.advance();
          if (stopped || !autoPlay || stage.engine.finished || !mounted) break;
          final waiter = Completer<void>();
          autoWaiter = waiter;
          autoTimer = Timer(currentWaitDuration(), () {
            autoWaiter = null;
            if (!waiter.isCompleted) waiter.complete();
          });
          await waiter.future;
        }
      }

      unawaited(runAutoPlay());
      final exitResult = await showAkDialog<Object>(
        context: context,
        builder: (dialog) => StatefulBuilder(
          builder: (dialog, setDialogState) {
            final c = AkControlTheme.colorsOf(dialog);
            return AkDialog(
              size: AkDialogSize.xl,
              showCloseButton: false,
              contentPadding: EdgeInsets.zero,
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: AspectRatio(
                      aspectRatio: 16 / 9,
                      child: StoryStage(
                        engine: stage.engine,
                        catalog: stage.catalog,
                        textures: stage.textures,
                      ),
                    ),
                  ),
                  AnimatedBuilder(
                    animation: stage.engine,
                    builder: (_, _) {
                      final issues = previewIssues(
                        compiled: compiled,
                        validated: warningIssues,
                        warnings: const [],
                        liveWarnings: stage.engine.warnings,
                      );
                      final maxIndex = math.max(start, end - 1);
                      final activeCursor = (stage.engine.cursor - 1).clamp(
                        start,
                        maxIndex,
                      );
                      final loc = locateCommand(compiled, activeCursor);
                      final displayScene = (loc?.sceneIndex ?? _scene) + 1;
                      final displayBeat = (loc?.beatIndex ?? _beat) + 1;
                      return AkTransportBar(
                        // 窄屏下自动换行：进度与退出按钮不占满整行，避免 320 宽向右溢出。
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            AkIconButton(
                              tooltip: autoPlay ? '暂停' : '继续播放',
                              size: AkControlSize.sm,
                              onPressed: () {
                                setDialogState(() => autoPlay = !autoPlay);
                                if (autoPlay) {
                                  unawaited(runAutoPlay());
                                } else {
                                  cancelAutoWait();
                                }
                              },
                              icon: autoPlay ? Icons.pause : Icons.play_arrow,
                            ),
                            AkIconButton(
                              tooltip: '重播',
                              size: AkControlSize.sm,
                              onPressed: () async {
                                setDialogState(() => autoPlay = false);
                                cancelAutoWait();
                                await stage.engine.rebuildBefore(
                                  start,
                                  resumeAudio: true,
                                );
                                if (!mounted) return;
                                setDialogState(() => autoPlay = true);
                                unawaited(runAutoPlay());
                              },
                              icon: Icons.replay,
                            ),
                            AkIconButton(
                              tooltip: '上一句',
                              size: AkControlSize.sm,
                              onPressed: stage.engine.cursor <= start
                                  ? null
                                  : () async {
                                      setDialogState(() => autoPlay = false);
                                      cancelAutoWait();
                                      await stage.engine.rebuildBefore(
                                        stage.engine.cursor - 1,
                                        resumeAudio: true,
                                      );
                                      if (!mounted) return;
                                      setDialogState(() => autoPlay = true);
                                      unawaited(runAutoPlay());
                                    },
                              icon: Icons.skip_previous,
                            ),
                            AkIconButton(
                              tooltip: '下一步',
                              size: AkControlSize.sm,
                              onPressed: stage.engine.finished
                                  ? null
                                  : stage.engine.advance,
                              icon: Icons.skip_next,
                            ),
                            AkButton(
                              variant: AkButtonVariant.ghost,
                              size: AkControlSize.xs,
                              label: speed == 1.0
                                  ? '1x'
                                  : speed == 1.5
                                  ? '1.5x'
                                  : '2x',
                              tooltip: '切换试播倍速',
                              onPressed: () => setDialogState(() {
                                speed = speed == 1.0
                                    ? 1.5
                                    : speed == 1.5
                                    ? 2.0
                                    : 1.0;
                              }),
                            ),
                            AkIconButton(
                              tooltip: muted ? '取消静音' : '静音',
                              size: AkControlSize.sm,
                              icon: muted ? Icons.volume_off : Icons.volume_up,
                              onPressed: () {
                                setDialogState(() => muted = !muted);
                                unawaited(stage.engine.audio.setMuted(muted));
                              },
                            ),
                            Text(
                              stage.engine.finished
                                  ? '播放完毕'
                                  : '第$displayScene幕 / 第$displayBeat镜 · '
                                        '${(stage.engine.cursor + 1).clamp(start + 1, end)}/$end',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: AkTypography.sans,
                                fontSize: AkTypography.md,
                                color: c.fgSecondary,
                              ),
                            ),
                            if (issues.isNotEmpty) ...[
                              AkIconButton(
                                tooltip: '预览提示（${issues.length}）',
                                size: AkControlSize.sm,
                                color: c.warning,
                                icon: Icons.warning_amber,
                                onPressed: () async {
                                  final goto = (await _issues(issues)).goto;
                                  if (goto == null ||
                                      !mounted ||
                                      !dialog.mounted) {
                                    return;
                                  }
                                  // 警告弹窗叠在试播弹窗之上：回传完整 EditorIssue（含幕/镜/指令坐标），
                                  // 避免把分镜局部 commandIndex 误当作全局编译游标。
                                  stopped = true;
                                  cancelAutoWait();
                                  Navigator.pop(dialog, goto);
                                },
                              ),
                            ],
                            AkIconButton(
                              tooltip: '退出试播',
                              size: AkControlSize.sm,
                              onPressed: () {
                                stopped = true;
                                cancelAutoWait();
                                Navigator.pop(dialog, null);
                              },
                              icon: Icons.close,
                            ),
                            AkIconButton(
                              tooltip: '退出并定位到当前指令',
                              size: AkControlSize.sm,
                              onPressed: () {
                                stopped = true;
                                cancelAutoWait();
                                final target = stage.engine.cursor - 1;
                                Navigator.pop(
                                  dialog,
                                  target < start ? start : target,
                                );
                              },
                              icon: Icons.my_location,
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
              ),
            );
          },
        ),
      );
      stopped = true;
      cancelAutoWait();
      if (mounted) {
        switch (exitResult) {
          case final EditorIssue issue:
            _gotoIssue(issue);
          case final int exitCursor:
            final place = locateCommand(compiled, exitCursor);
            if (place != null) {
              _navigateTo(
                place.sceneIndex,
                place.beatIndex,
                commandIndex: place.commandIndex,
              );
            }
        }
      }
      cancelAutoWait();
    } on Object catch (error, stack) {
      // 正常关闭试播弹窗走上面的成功路径，只有真实异常才提示失败。
      debugPrint('试播失败：$error\n$stack');
      if (mounted) _message('试播失败，请检查脚本和素材后重试');
    } finally {
      cancelAutoWait();
      prepared?.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _newProject() async {
    final name = await _title('新建作品', '未命名剧情');
    if (mounted && name != null) {
      _open(EditorProject.create(name), save: true);
    }
  }

  Future<void> _renameProject(EditorProject target) async {
    final name = await _title('重命名作品', target.title);
    if (!mounted || name == null || name == target.title) return;
    final next = target.copyWith(title: name);
    if (target.id == _project?.id) {
      _change(next);
      return;
    }
    try {
      await widget.storage.save(next);
      if (!mounted) return;
      setState(() => _drafts[target.id] = next);
      _agentSessionManager.updateProjectTitle(next.id, next.title);
    } catch (_) {
      _message('重命名失败，请稍后重试');
    }
  }

  Future<void> _duplicateProject([EditorProject? source]) async {
    final original = source ?? _project;
    if (original == null) return;
    final name = await _title('复制作品', '${original.title} 副本');
    if (!mounted || name == null) return;
    _open(
      EditorProject(
        id: newProjectId(),
        title: name,
        scenes: original.scenes,
        assets: original.assets,
        prtsAssets: original.prtsAssets,
        derivedFrom: original.derivedFrom,
      ),
      save: true,
    );
  }

  String _sourceTitle(String path) {
    final title = widget.sourceStoryTitle?.call(path).trim();
    if (title != null && title.isNotEmpty) return title;
    final file = path.split('/').last;
    final dot = file.lastIndexOf('.');
    return dot > 0 ? file.substring(0, dot) : file;
  }

  Widget _worksState() {
    final drafts = _drafts.values.where((d) => d.deletedAt == null).toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    final deleted = _drafts.values.where((d) => d.deletedAt != null).toList()
      ..sort((a, b) => b.deletedAt!.compareTo(a.deletedAt!));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const AkHeading('我的作品'),
            const SizedBox(height: 16),
            for (final draft in drafts)
              Padding(
                padding: const EdgeInsets.only(bottom: AkSpacing.s2),
                child: AkContextMenuRegion<String>(
                  enableLongPress: true,
                  mobileSheetTitle: draft.title,
                  itemBuilder: (_, _) => [
                    AkMenuEntry.header(draft.title),
                    const AkMenuEntry(
                      value: 'open',
                      label: '打开编辑',
                      icon: Icons.edit_note,
                    ),
                    AkMenuEntry(
                      value: 'play',
                      enabled: widget.onPlayProject != null,
                      label: '播放',
                      icon: Icons.play_arrow,
                    ),
                    const AkMenuEntry(
                      value: 'rename',
                      label: '重命名',
                      icon: Icons.edit_outlined,
                    ),
                    const AkMenuEntry(
                      value: 'duplicate',
                      label: '复制',
                      icon: Icons.copy,
                    ),
                    if (draft.derivedFrom != null)
                      const AkMenuEntry(
                        value: 'source',
                        label: '在剧情馆查看原剧情',
                        icon: Icons.explore_outlined,
                      ),
                    const AkMenuEntry.divider(),
                    const AkMenuEntry(
                      value: 'delete',
                      danger: true,
                      label: '删除',
                      icon: Icons.delete_outline,
                    ),
                  ],
                  onSelected: (action) async {
                    switch (action) {
                      case 'open':
                        _open(draft);
                      case 'play':
                        if (widget.onPlayProject != null) {
                          await widget.onPlayProject!(draft);
                        }
                      case 'rename':
                        await _renameProject(draft);
                      case 'duplicate':
                        await _duplicateProject(draft);
                      case 'source':
                        if (draft.derivedFrom != null) {
                          widget.onOpenSourceStory?.call(draft.derivedFrom!);
                        }
                      case 'delete':
                        await _deleteProject(draft);
                    }
                  },
                  child: AkCard(
                    padding: EdgeInsets.zero,
                    child: AkListItem(
                      leading: const Icon(Icons.auto_stories_outlined),
                      title: Text(draft.title),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${draft.scenes.length} 幕 · 最近修改 ${draft.updatedAt.toLocal().toString().split('.').first}',
                          ),
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              AkTag(
                                draft.derivedFrom == null ? '原创' : '派生',
                                tone: draft.derivedFrom == null
                                    ? AkTagTone.subtle
                                    : AkTagTone.accentSoft,
                              ),
                              if (_agentSessionManager.taskForProject(
                                    draft.id,
                                  )
                                  case final bgTask?)
                                switch (bgTask.state) {
                                  AgentBackgroundTaskState.running =>
                                    const AkTag(
                                      '助手运行中',
                                      tone: AkTagTone.accentSoft,
                                    ),
                                  AgentBackgroundTaskState.awaitingConfirm =>
                                    const AkTag(
                                      '助手待确认',
                                      tone: AkTagTone.warningSoft,
                                    ),
                                  AgentBackgroundTaskState.completed =>
                                    const AkTag(
                                      '助手已完成',
                                      tone: AkTagTone.successSoft,
                                    ),
                                  AgentBackgroundTaskState.failed =>
                                    const AkTag(
                                      '助手失败',
                                      tone: AkTagTone.dangerSoft,
                                    ),
                                },
                              if (draft.derivedFrom != null)
                                Text(
                                  '来源：${_sourceTitle(draft.derivedFrom!)}',
                                  overflow: TextOverflow.ellipsis,
                                ),
                            ],
                          ),
                        ],
                      ),
                      trailing: AkMenuButton<String>(
                        tooltip: '作品操作',
                        size: AkControlSize.sm,
                        onSelected: (action) async {
                          switch (action) {
                            case 'play':
                              if (widget.onPlayProject != null) {
                                await widget.onPlayProject!(draft);
                              }
                            case 'rename':
                              await _renameProject(draft);
                            case 'duplicate':
                              await _duplicateProject(draft);
                            case 'source':
                              if (draft.derivedFrom != null) {
                                widget.onOpenSourceStory?.call(
                                  draft.derivedFrom!,
                                );
                              }
                            case 'delete':
                              await _deleteProject(draft);
                          }
                        },
                        itemBuilder: (_) => [
                          AkMenuEntry(
                            value: 'play',
                            enabled: widget.onPlayProject != null,
                            label: '播放',
                          ),
                          const AkMenuEntry(value: 'rename', label: '重命名'),
                          const AkMenuEntry(value: 'duplicate', label: '复制'),
                          if (draft.derivedFrom != null)
                            const AkMenuEntry(
                              value: 'source',
                              label: '在剧情馆查看原剧情',
                            ),
                          const AkMenuEntry(
                            value: 'delete',
                            danger: true,
                            label: '删除',
                          ),
                        ],
                      ),
                      onTap: () => _open(draft),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: [
                AkButton(
                  onPressed: _newProject,
                  icon: Icons.add,
                  label: '新建作品',
                  variant: AkButtonVariant.primary,
                  size: AkControlSize.md,
                ),
                AkButton(
                  onPressed: _import,
                  icon: Icons.upload_file,
                  label: '导入作品',
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.md,
                ),
              ],
            ),
            if (deleted.isNotEmpty) ...[
              const SizedBox(height: 20),
              AkAccordion(
                title: '最近删除（保留 30 天）',
                subtitle: '共 ${deleted.length} 个作品，超期后自动清理',
                children: [
                  for (final draft in deleted)
                    AkListItem(
                      showBottomBorder: draft != deleted.last,
                      title: Text(draft.title),
                      subtitle: Text(
                        '删除于 ${draft.deletedAt!.toLocal().toString().split('.').first}',
                      ),
                      trailing: Wrap(
                        spacing: 8,
                        children: [
                          AkButton(
                            variant: AkButtonVariant.ghost,
                            size: AkControlSize.sm,
                            onPressed: () => _restoreProject(draft),
                            label: '恢复',
                          ),
                          AkButton(
                            variant: AkButtonVariant.danger,
                            size: AkControlSize.sm,
                            onPressed: () => _purgeProject(draft),
                            label: '彻底删除',
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _emptyState() => AkEmpty(
    icon: Icons.auto_stories_outlined,
    title: '还没有本地作品',
    message: '新建、导入或从剧情馆派生一个作品，作品会自动保存到本地。',
    action: Wrap(
      spacing: 10,
      runSpacing: 10,
      alignment: WrapAlignment.center,
      children: [
        AkButton(
          onPressed: _newProject,
          icon: Icons.add,
          label: '新建作品',
          variant: AkButtonVariant.primary,
          size: AkControlSize.md,
        ),
        AkButton(
          onPressed: () =>
              _open(EditorProject.example(), save: false, transient: true),
          icon: Icons.auto_stories_outlined,
          label: '体验三镜示例',
          variant: AkButtonVariant.standard,
          size: AkControlSize.md,
        ),
        AkButton(
          onPressed: _import,
          icon: Icons.upload_file,
          label: '导入作品',
          variant: AkButtonVariant.standard,
          size: AkControlSize.md,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final embeddedBar = _buildEmbeddedAgentBackgroundBar();
    if (_project == null) {
      final content = _loaded
          ? _drafts.isEmpty
                ? _emptyState()
                : _worksState()
          : const Center(child: AkSpinner(size: 28));
      final body = embeddedBar == null
          ? content
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: content),
                embeddedBar,
              ],
            );
      // 移动端毛玻璃底栏使用 extendBody: true，编辑器自身不是单一滚动列表，
      // 需消费底部安全区避免对话输入框、抽屉和底部状态条被底栏遮挡；
      // 软键盘弹出时 Scaffold 会收起底栏内边距，不会产生多余留白。
      return SafeArea(top: false, left: false, right: false, child: body);
    }
    // 播放头快捷键的默认焦点。文本框聚焦时方向键/空格交还给文本编辑
    //（Action.isEnabled=false 时快捷键系统继续向上冒泡）；舞台聚焦时方向键让位微调。
    bool focusInTextField() {
      final focus = FocusManager.instance.primaryFocus;
      if (focus == null) return false;
      var found = false;
      focus.context?.visitAncestorElements((element) {
        final widget = element.widget;
        if (widget is EditableText ||
            widget is TextField ||
            widget is TextFormField) {
          found = true;
          return false;
        }
        return true;
      });
      return found;
    }

    bool stageFocused() =>
        FocusManager.instance.primaryFocus?.debugLabel == '剧情舞台';

    return SafeArea(
      top: false,
      left: false,
      right: false,
      child: Shortcuts(
        shortcuts: <ShortcutActivator, Intent>{
          const SingleActivator(LogicalKeyboardKey.space):
              const _TogglePlayIntent(),
          const SingleActivator(LogicalKeyboardKey.arrowLeft):
              const _StepStopIntent(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight):
              const _StepStopIntent(1),
          const SingleActivator(LogicalKeyboardKey.arrowLeft, shift: true):
              const _StepCommandIntent(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight, shift: true):
              const _StepCommandIntent(1),
          const SingleActivator(LogicalKeyboardKey.home): const _GotoIntent(true),
          const SingleActivator(LogicalKeyboardKey.end): const _GotoIntent(false),
          // P0-3：撤销/重做/剪贴板/副本/删除/全选/命令面板
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true):
              const _UndoIntent(),
          const SingleActivator(LogicalKeyboardKey.keyZ, meta: true):
              const _UndoIntent(),
          const SingleActivator(LogicalKeyboardKey.keyY, control: true):
              const _RedoIntent(),
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: true,
            shift: true,
          ): const _RedoIntent(),
          const SingleActivator(LogicalKeyboardKey.keyZ, meta: true, shift: true):
              const _RedoIntent(),
          const SingleActivator(LogicalKeyboardKey.keyC, control: true):
              const _CopyCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyC, meta: true):
              const _CopyCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyX, control: true):
              const _CutCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyX, meta: true):
              const _CutCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyV, control: true):
              const _PasteCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyV, meta: true):
              const _PasteCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyD, control: true):
              const _DuplicateCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyD, meta: true):
              const _DuplicateCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyA, control: true):
              const _SelectAllCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyA, meta: true):
              const _SelectAllCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.delete):
              const _DeleteCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.backspace):
              const _DeleteCommandsIntent(),
          const SingleActivator(LogicalKeyboardKey.keyK, control: true):
              const _CommandPaletteIntent(),
          const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
              const _CommandPaletteIntent(),
          const SingleActivator(LogicalKeyboardKey.enter, control: true):
              const _ContinueDialogueIntent(),
          const SingleActivator(LogicalKeyboardKey.enter, meta: true):
              const _ContinueDialogueIntent(),
          // P1-4：导航历史 Alt+← / Alt+→
          const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
              const _NavHistoryIntent(-1),
          const SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
              const _NavHistoryIntent(1),
        },
        child: Actions(
          actions: {
            _ContinueDialogueIntent: CallbackAction<_ContinueDialogueIntent>(
              onInvoke: (_) {
                if (!_busy &&
                    _workspace == _EditorWorkspace.stage &&
                    focusInTextField()) {
                  _continueDialogue();
                }
                return null;
              },
            ),
            _TogglePlayIntent: _GuardedAction<_TogglePlayIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _togglePlay(),
            ),
            _StepStopIntent: _GuardedAction<_StepStopIntent>(
              blocked: () =>
                  focusInTextField() ||
                  stageFocused() ||
                  _workspace != _EditorWorkspace.stage,
              handler: (intent) => _stepStop(intent.delta),
            ),
            _StepCommandIntent: _GuardedAction<_StepCommandIntent>(
              blocked: () =>
                  focusInTextField() ||
                  stageFocused() ||
                  _workspace != _EditorWorkspace.stage,
              handler: (intent) => _stepCommand(intent.delta),
            ),
            _GotoIntent: _GuardedAction<_GotoIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (intent) => intent.toStart
                  ? _selectCommand(0)
                  : _selectCommand(_beatLength - 1),
            ),
            _UndoIntent: _GuardedAction<_UndoIntent>(
              blocked: focusInTextField,
              handler: (_) {
                if (!_busy && _undo.isNotEmpty) _history(redo: false);
                return null;
              },
            ),
            _RedoIntent: _GuardedAction<_RedoIntent>(
              blocked: focusInTextField,
              handler: (_) {
                if (!_busy && _redo.isNotEmpty) _history(redo: true);
                return null;
              },
            ),
            _CopyCommandsIntent: _GuardedAction<_CopyCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _copySelectedCommands(),
            ),
            _CutCommandsIntent: _GuardedAction<_CutCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _copySelectedCommands(cut: true),
            ),
            _PasteCommandsIntent: _GuardedAction<_PasteCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _pasteClipboardCommands(),
            ),
            _DuplicateCommandsIntent: _GuardedAction<_DuplicateCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _duplicateSelectedCommands(),
            ),
            _DeleteCommandsIntent: _GuardedAction<_DeleteCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _deleteSelectedCommands(),
            ),
            _SelectAllCommandsIntent: _GuardedAction<_SelectAllCommandsIntent>(
              blocked: () =>
                  focusInTextField() || _workspace != _EditorWorkspace.stage,
              handler: (_) => _selectAllCommands(),
            ),
            _CommandPaletteIntent: _GuardedAction<_CommandPaletteIntent>(
              blocked: () => _busy || focusInTextField(),
              handler: (_) => _openCommandPalette(),
            ),
            _NavHistoryIntent: _GuardedAction<_NavHistoryIntent>(
              blocked: focusInTextField,
              handler: (intent) => _stepNavHistory(intent.delta),
            ),
          },
          child: Focus(
            autofocus: true,
            skipTraversal: true,
            debugLabel: '编辑器快捷键',
            child: _editorBody(),
          ),
        ),
      ),
    );
  }

  Widget _editorBody() => LayoutBuilder(
    builder: (context, size) {
      final W = size.maxWidth;
      _lastLayoutWidth = W;
      final c = AkControlTheme.colorsOf(context);
      final wide = W >= 960;
      final landscape = !wide && W >= 580 && size.maxHeight < 530;
      final agentOpen = _agentPanelOpen && _project != null;
      final ultra = W >= 1440;
      final desktopFocus = W >= 1040 && W < 1440;
      final mediumOverlay = W >= 700 && W < 1040;
      final phoneFullScreen = W < 700;
      final dockedAgent = agentOpen && (ultra || desktopFocus);
      final focusDock = desktopFocus && agentOpen;
      const minAgentW = 320.0;
      final maxAgentW = ultra ? 480.0 : 440.0;
      final defaultAgentW = ultra ? 380.0 : 360.0;
      final agentWidth = dockedAgent
          ? (_agentPanelWidth ?? defaultAgentW)
                .clamp(minAgentW, maxAgentW)
                .toDouble()
          : 0.0;
      final effectiveW = W - agentWidth;
      final innerWide = effectiveW >= 960;
      final innerLandscape =
          !innerWide && effectiveW >= 580 && size.maxHeight < 530;
      final issues = _validationCache;
      final stage = EditorStage(
        key: _stageKey,
        project: project,
        scene: _scene,
        beat: _beat,
        selected: _command,
        resources: _resources,
        playing: _playing,
        loop: _loop,
        speed: _speed,
        snapEnabled: widget.settings.editorStageSnap,
        settings: widget.settings,
        active: _workspace == _EditorWorkspace.stage,
        onPlayhead: _onPlayhead,
        onPlaybackEnded: () => setState(() => _playing = false),
        onSkippedCommandsChanged: (indices) {
          if (!mounted) return;
          setState(() => _skippedCommands = indices);
        },
        onSelectCommand: (index) {
          _selectCommand(index);
          if (_workspace == _EditorWorkspace.board &&
              index >= 0 &&
              index < beat.commands.length) {
            setState(() {
              _timelineSource = (scene: _scene, beat: _beat, command: index);
              if (_timelinePanelCollapsed) {
                _timelinePanelCollapsed = false;
                unawaited(_saveLayoutSettings());
              }
            });
          }
        },
        onInheritedDrag: _handleInheritedStageDrag,
        onGotoInheritedSource: (s, b, c) =>
            _gotoInheritedSource(s, b, c, showToast: true),
        onOverrideInherited: _overrideInheritedStage,
        onDeleteCommand: (index) => _commandAction(index, 'delete'),
        onAddCommand: _workspace == _EditorWorkspace.stage
            ? () => unawaited(_showCommandChooser())
            : null,
        onFullscreenPreview: () =>
            unawaited(_preview(widget.settings.editorPreviewRange)),
        onMove: (index, values) {
          _change(
            _withCommands(
              [...beat.commands]
                ..[index] = beat.commands[index].withArgs(values),
            ),
            selected: index,
            timelineSource: _workspace == _EditorWorkspace.board
                ? (scene: _scene, beat: _beat, command: index)
                : null,
          );
        },
        onIssues: (messages, {title = '提示', allowExport = false}) => _issues(
          [for (final message in messages) EditorIssue(message)],
          title: title,
          allowExport: allowExport,
        ).then((outcome) => outcome.proceed),
      );
      final transport = _transportBar();
      // 桌面常驻与窄屏抽屉共用同一份结构树定义，点击分镜后由调用方决定是否关闭抽屉。
      Widget structureTreeOf({VoidCallback? onSelected}) => EditorStructureTree(
        project: project,
        activeScene: _scene,
        activeBeat: _beat,
        issues: issues,
        onSelectBeat: (si, bi) {
          onSelected?.call();
          _navigateTo(
            si,
            bi,
            commandIndex: -1,
            workspace: _workspace == _EditorWorkspace.board
                ? _EditorWorkspace.stage
                : null,
          );
        },
        onSceneAction: _sceneActionAt,
        onBeatAction: _beatActionAt,
        onMarkScene: _markScene,
        onMarkBeat: _markBeat,
        onMoveBeat: _moveBeatTo,
        onOpenSearch: _openGlobalSearch,
        onPreviewFromBeat: _previewFromBeat,
      );
      final structureTree = structureTreeOf();

      Widget centerContent;
      if (_workspace == _EditorWorkspace.board) {
        final timeline = EditorTimeline.of(project, _scene);
        final playhead = timeline.columnOf(_beat, _command);
        final source = _timelineSource;
        final affected = source == null
            ? <BeatRef>{}
            : {
                for (
                  var sceneIndex = source.scene;
                  sceneIndex < project.scenes.length;
                  sceneIndex++
                )
                  for (final beatIndex in EditorTimeline.of(
                    project,
                    sceneIndex,
                  ).affectedBeats(source))
                    (scene: sceneIndex, beat: beatIndex),
              };
        final compact = !innerWide && !innerLandscape;
        final useExternalPanel = !compact && size.maxHeight >= 350;
        final board = EditorBoardView(
          project: project,
          activeScene: _scene,
          activeBeat: _beat,
          issues: issues,
          compact: !innerWide && !innerLandscape,
          resources: _resources,
          affectedBeats: affected,
          onPreviewBeat: compact ? null : (si, bi) => _navigateTo(si, bi),
          onOpenBeat: (si, bi) =>
              _navigateTo(si, bi, workspace: _EditorWorkspace.stage),
          onAddBeat: _addBeatToScene,
          onInsertBeatAfter: (si, bi) => _beatActionAt(si, bi, 'add'),
          onDuplicateBeats: _duplicateBeats,
          onDeleteBeats: _deleteBeats,
          onMoveBeat: _moveBeatTo,
          onMarkBeat: _markBeat,
          onRenameBeat: (si, bi) => _beatActionAt(si, bi, 'rename'),
          onPreviewFromBeat: _previewFromBeat,
          onBatchMarkBeats: _batchMarkBeats,
          onMoveBeatsToScene: _moveBeatsToScene,
          onSceneAction: _sceneActionAt,
          onMarkScene: _markScene,
        );
        final lanes = EditorTimelineView(
          timeline: timeline,
          project: project,
          playhead: playhead,
          source: source,
          affectedCount: affected.length,
          missing: _timelineMissing,
          externalInspector: useExternalPanel,
          inspectorExpanded: !_timelinePanelCollapsed,
          onToggleInspector: useExternalPanel
              ? () {
                  setState(
                    () => _timelinePanelCollapsed = !_timelinePanelCollapsed,
                  );
                  unawaited(_saveLayoutSettings());
                }
              : null,
          boardCollapsed: _timelineBoardCollapsed,
          onToggleBoardCollapsed: useExternalPanel
              ? () => setState(
                  () => _timelineBoardCollapsed = !_timelineBoardCollapsed,
                )
              : null,
          monitor: IgnorePointer(child: stage),
          materials: TimelineMaterialBox(
            key: ValueKey(project.id),
            project: project,
            resources: _resources,
            storage: widget.storage,
            onInsertMaterial: (material, {characterSlot}) =>
                _insertMaterialFromBox(
                  timeline,
                  playhead,
                  material,
                  characterSlot: characterSlot,
                ),
            canReplaceSelected: (type) =>
                _replaceableSelectedMedia(timeline, playhead, type) != null,
            onReplaceSelected: (material) {
              final target = _replaceableSelectedMedia(
                timeline,
                playhead,
                material.type,
              );
              if (target != null) {
                _replaceTimelineMedia(target.$1, target.$2, material);
              }
            },
          ),
          inspector: source == null
              ? const SizedBox.shrink()
              : ListView(
                  padding: const EdgeInsets.all(8),
                  children: [_buildTimelineInspector(source)],
                ),
          onSeek: (address) => _seekTimeline(address),
          onSelectSource: (cursor, source) =>
              _seekTimeline(cursor, source: source),
          onOpen: _openTimelineAddress,
          onInsert: _insertTimelineCommands,
          onSplit: (address, command) {
            _insertTimelineCommands(address, [command]);
            setState(() => _timelineSource = address);
          },
          onResize: _applyTimelineResize,
          onReplace: _replaceTimelineMedia,
          onFreeze: (commands) =>
              _insertTimelineCommands(timeline.insertAfter(playhead), commands),
          onDeleteCommand: _deleteTimelineCommand,
          onPickReplaceMedia: _pickReplaceTimelineMedia,
          onPickInsertMedia: _pickInsertTimelineMedia,
          onInsertBeatAfter: (beatIndex) =>
              _beatActionAt(_scene, beatIndex, 'add'),
        );
        centerContent = compact
            ? board
            : size.maxHeight < 350
            ? Column(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      child: AkButton(
                        icon: _compactTimeline
                            ? Icons.view_module_outlined
                            : Icons.view_timeline_outlined,
                        label: _compactTimeline ? '分镜卡片' : '可视化轨道',
                        variant: AkButtonVariant.ghost,
                        size: AkControlSize.xs,
                        onPressed: () => setState(
                          () => _compactTimeline = !_compactTimeline,
                        ),
                      ),
                    ),
                  ),
                  Expanded(child: _compactTimeline ? lanes : board),
                ],
              )
            : LayoutBuilder(
                builder: (context, boardBox) {
                  final totalW = boardBox.maxWidth;
                  final totalH = boardBox.maxHeight;
                  const minPanelW = 280.0;
                  final maxPanelW = math.max(
                    minPanelW,
                    math.min(680.0, totalW * 0.55),
                  );
                  final defaultPanelW = (totalW * 0.28).clamp(
                    math.min(310.0, maxPanelW),
                    math.min(520.0, maxPanelW),
                  );
                  final selectedSpan = source == null
                      ? null
                      : timeline.spanForSource(playhead, source);
                  final inspectorPanel = _timelinePanelCollapsed
                      ? null
                      : EditorTimelineInspectorPanel(
                          project: project,
                          timeline: timeline,
                          playhead: playhead,
                          sceneIndex: _scene,
                          beatIndex: _beat,
                          commandIndex: _command,
                          source: source,
                          selectedSpan: selectedSpan,
                          affectedCount: affected.length,
                          playing: _playing,
                          busy: _busy,
                          monitor: stage,
                          inspector: source == null
                              ? null
                              : _buildTimelineInspector(
                                  source,
                                  includeContextHeader: false,
                                ),
                          onCollapse: () {
                            setState(() => _timelinePanelCollapsed = true);
                            unawaited(_saveLayoutSettings());
                          },
                          onTogglePlay: _togglePlay,
                          onStepStop: _stepStop,
                          onFullscreenPreview: () =>
                              _preview(widget.settings.editorPreviewRange),
                          onOpenInStage: () => _navigateTo(
                            _scene,
                            _beat,
                            commandIndex: _command,
                            workspace: _EditorWorkspace.stage,
                          ),
                          onSelectSource: (cursor, nextSource) =>
                              _seekTimeline(cursor, source: nextSource),
                          onOpenSource: _openTimelineAddress,
                          onSplit: (span) {
                            final (address, command) = timeline.splitOperation(
                              span,
                              playhead,
                            );
                            _insertTimelineCommands(address, [command]);
                            setState(() => _timelineSource = address);
                          },
                          onTrim: (span) {
                            final plan = timeline.planResize(
                              span,
                              TimelineResizeEdge.end,
                              playhead + 1,
                            );
                            if (plan != null) {
                              _applyTimelineResize(plan);
                            }
                          },
                          onFreeze: (commands) => _insertTimelineCommands(
                            timeline.insertAfter(playhead),
                            commands,
                          ),
                        );

                  // 仅让尺寸容器监听 _splitRevision，拖拽分割条时不触发整个页面与舞台树重建。
                  return ValueListenableBuilder<int>(
                    valueListenable: _splitRevision,
                    builder: (context, _, _) {
                      final panelWidth = (_timelinePanelWidth ?? defaultPanelW)
                          .clamp(math.min(minPanelW, maxPanelW), maxPanelW)
                          .toDouble();

                      Widget leftArea;
                      if (_timelineBoardCollapsed) {
                        leftArea = lanes;
                      } else {
                        const splitterH = 10.0;
                        final usableH = math.max(160.0, totalH - splitterH);
                        final minPaneH = math.min(110.0, usableH * 0.25);
                        final boardH = (usableH * _boardTimelineRatio).clamp(
                          minPaneH,
                          usableH - minPaneH,
                        );
                        final lanesH = usableH - boardH;
                        leftArea = Column(
                          children: [
                            SizedBox(height: boardH, child: board),
                            EditorSplitHandle(
                              key: const ValueKey('board-timeline-splitter'),
                              axis: Axis.vertical,
                              tooltip: '拖拽调整故事板与滑轨高度比例（双击复位）',
                              onDragStart: () => _dragStartBoardH = boardH,
                              onDragDelta: (totalDy) {
                                if (usableH <= 0) return;
                                final nextRatio =
                                    ((_dragStartBoardH + totalDy) / usableH)
                                        .clamp(0.18, 0.82);
                                if (nextRatio != _boardTimelineRatio) {
                                  _boardTimelineRatio = nextRatio;
                                  _splitRevision.value++;
                                }
                              },
                              onDragEnd: _saveLayoutSettings,
                              onDoubleTap: () {
                                _boardTimelineRatio = 0.60;
                                _splitRevision.value++;
                                unawaited(_saveLayoutSettings());
                              },
                            ),
                            SizedBox(height: lanesH, child: lanes),
                          ],
                        );
                      }

                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: leftArea),
                          if (inspectorPanel != null) ...[
                            EditorSplitHandle(
                              key: const ValueKey('timeline-panel-splitter'),
                              axis: Axis.horizontal,
                              tooltip: '拖拽调整右侧检视面板宽度（双击恢复自适应宽度）',
                              onDragStart: () => _dragStartPanelW = panelWidth,
                              onDragDelta: (totalDx) {
                                final nextWidth = (_dragStartPanelW - totalDx)
                                    .clamp(
                                      math.min(minPanelW, maxPanelW),
                                      maxPanelW,
                                    )
                                    .toDouble();
                                if (nextWidth != _timelinePanelWidth) {
                                  _timelinePanelWidth = nextWidth;
                                  _splitRevision.value++;
                                }
                              },
                              onDragEnd: _saveLayoutSettings,
                              onDoubleTap: () {
                                _timelinePanelWidth = null;
                                _splitRevision.value++;
                                unawaited(
                                  _saveLayoutSettings(clearPanelWidth: true),
                                );
                              },
                            ),
                            SizedBox(width: panelWidth, child: inspectorPanel),
                          ] else ...[
                            const AkDivider(vertical: true),
                            EditorTimelineCollapsedStrip(
                              hasSource: source != null,
                              onExpand: () {
                                setState(() => _timelinePanelCollapsed = false);
                                unawaited(_saveLayoutSettings());
                              },
                            ),
                          ],
                        ],
                      );
                    },
                  );
                },
              );
      } else if (_workspace == _EditorWorkspace.script) {
        centerContent = EditorScriptView(
          key: _scriptKey,
          project: project,
          activeScene: _scene,
          activeBeat: _beat,
          compact: !innerWide && !innerLandscape,
          formVersion: _formVersion,
          state: _scriptState,
          canUndo: _undo.isNotEmpty,
          onUndo: () {
            if (!_busy && _undo.isNotEmpty) _history(redo: false);
          },
          onEditRow: _editScriptRow,
          onBatchReplaceSpeaker: _batchReplaceScriptSpeaker,
          onReplaceMatch: _replaceScriptMatch,
          onReplaceAllMatches: _replaceAllScriptMatches,
          onJumpToRow: (row) => _navigateTo(
            row.sceneIndex,
            row.beatIndex,
            commandIndex: row.commandIndex,
            workspace: _EditorWorkspace.stage,
          ),
          onJumpToStructure: (sceneIndex, beatIndex, commandIndex) =>
              _navigateTo(
                sceneIndex,
                beatIndex,
                commandIndex: commandIndex,
                workspace: _EditorWorkspace.stage,
              ),
          onExportScript: _exportScriptFormat,
          onAppendDialogue: _appendDialogue,
          onAppendDialogueGroups: _appendDialogueGroups,
          onInsertDialogueAfter: _insertDialogueAfterRow,
          onDuplicateRow: _duplicateScriptRow,
          onDeleteRows: _deleteScriptRows,
        );
      } else if (innerWide || focusDock) {
        centerContent = Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Column(
                children: [
                  Flexible(
                    flex: 5,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Center(child: stage),
                    ),
                  ),
                  transport,
                  _timelineInheritance(),
                  const AkDivider(),
                  Expanded(flex: 4, child: _commands(inlineInspector: false)),
                ],
              ),
            ),
            if (!focusDock) ...[
              const AkDivider(vertical: true),
              SizedBox(
                width: 300,
                child: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [_buildInspectorWidget()],
                ),
              ),
            ],
          ],
        );
      } else if (innerLandscape) {
        centerContent = Row(
          children: [
            Expanded(
              child: Column(
                children: [
                  Expanded(child: Center(child: stage)),
                  transport,
                  _timelineInheritance(),
                  _outline(vertical: false, showScene: false),
                ],
              ),
            ),
            const AkDivider(vertical: true),
            Expanded(
              child: Column(
                children: [
                  _sceneBar(),
                  Expanded(
                    child: _commands(
                      inlineInspector: false,
                      mobileLayout: true,
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      } else {
        centerContent = LayoutBuilder(
          builder: (context, bodyBox) {
            final showCompactHeader = bodyBox.maxHeight >= 300;
            final stageMaxH = math.min(
              math.max(0.0, (bodyBox.maxWidth - 16) * 9 / 16),
              math.max(80.0, bodyBox.maxHeight * 0.30),
            );
            return Column(
              children: [
                if (showCompactHeader) ...[
                  _sceneBar(),
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: stageMaxH),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: stage,
                      ),
                    ),
                  ),
                  transport,
                  _timelineInheritance(),
                  _outline(vertical: false, showScene: false),
                  const AkDivider(),
                ],
                Expanded(
                  child: _commands(
                    inlineInspector: false,
                    mobileLayout: true,
                  ),
                ),
              ],
            );
          },
        );
      }
      final workspaceContent = _workspace == _EditorWorkspace.script
          ? Stack(
              fit: StackFit.expand,
              children: [
                centerContent,
                Offstage(offstage: true, child: stage),
              ],
            )
          : centerContent;
      final displayedWorkspace = phoneFullScreen && agentOpen
          ? _agentPanelPane()
          : workspaceContent;
      final rightDock = agentOpen && (ultra || desktopFocus)
          ? SizedBox(
              width: agentWidth,
              child: focusDock ? _agentRightDock() : _agentPanelPane(),
            )
          : null;

      final embeddedBar = _buildEmbeddedAgentBackgroundBar();
      return Stack(
        fit: StackFit.expand,
        children: [
          AbsorbPointer(
            absorbing: _isProjectMutating(_project?.id),
            child: Column(
              children: [
                _toolbar(wide: wide, compact: !wide && !landscape),
                ?_buildMcpCollaborationBanner(),
                if (wide) _breadcrumbBar(),
                if (_busy)
                  const AkProgress(value: null, height: 2)
                else
                  const AkDivider(),
                Expanded(
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (!_structureCollapsed) ...[
                              SizedBox(
                                width: _structureWidth,
                                child: structureTree,
                              ),
                              EditorSplitHandle(
                                key: const ValueKey('structure-tree-splitter'),
                                axis: Axis.horizontal,
                                tooltip: '拖拽调整结构树宽度（180–340px）',
                                onDragStart: () =>
                                    _dragStartStructureW = _structureWidth,
                                onDragDelta: (totalDx) {
                                  final next = (_dragStartStructureW + totalDx)
                                      .clamp(
                                        _structureMinWidth,
                                        _structureMaxWidth,
                                      )
                                      .toDouble();
                                  if (next != _structureWidth) {
                                    setState(() => _structureWidth = next);
                                  }
                                },
                              ),
                            ],
                            const AkDivider(vertical: true),
                            Expanded(
                              child: KeyedSubtree(
                                key: const ValueKey('editor-workspace-pane'),
                                child: displayedWorkspace,
                              ),
                            ),
                            if (rightDock != null) ...[
                              EditorSplitHandle(
                                key: const ValueKey('agent-panel-splitter'),
                                axis: Axis.horizontal,
                                tooltip: '拖拽调整助手栏宽度（双击复位默认宽度）',
                                onDragStart: () =>
                                    _dragStartAgentW = agentWidth,
                                onDragDelta: (totalDx) {
                                  final next = (_dragStartAgentW - totalDx)
                                      .clamp(minAgentW, maxAgentW)
                                      .toDouble();
                                  if (next != _agentPanelWidth) {
                                    setState(() => _agentPanelWidth = next);
                                  }
                                },
                                onDragEnd: () =>
                                    unawaited(_saveLayoutSettings()),
                                onDoubleTap: () {
                                  setState(() => _agentPanelWidth = null);
                                  unawaited(
                                    _saveLayoutSettings(
                                      clearAgentPanelWidth: true,
                                    ),
                                  );
                                },
                              ),
                              const AkDivider(vertical: true),
                              rightDock,
                            ],
                          ],
                        )
                      : displayedWorkspace,
                ),
                ?embeddedBar,
              ],
            ),
          ),
          if (_videoExportController != null &&
              _videoExportController!.minimized)
            _buildBackgroundExportBar(),
          if (mediumOverlay && agentOpen)
            Positioned(
              top: 0,
              bottom: 0,
              right: 0,
              width: math.min(360.0, W * 0.9),
              child: Container(
                key: const Key('editor-agent-overlay'),
                decoration: BoxDecoration(
                  color: c.bgSurface,
                  border: Border(left: BorderSide(color: c.border)),
                ),
                child: _agentPanelPane(),
              ),
            ),
          if (!innerWide &&
              _workspace == _EditorWorkspace.stage &&
              _mobileInspectorOpen &&
              _command >= 0 &&
              _command < beat.commands.length &&
              !agentOpen &&
              !_multiSelect &&
              !_structureDrawerOpen)
            _mobileInspectorSheetOverlay(size.maxHeight),
          if (_structureDrawerOpen)
            _structureDrawerOverlay(
              structureTreeOf(
                onSelected: () => setState(() => _structureDrawerOpen = false),
              ),
            ),
        ],
      );
    },
  );

  /// 窄屏结构树侧边抽屉（P1-15）：直接用页面内覆盖层，不引入 Material Drawer。
  Widget _structureDrawerOverlay(Widget tree) {
    final c = AkControlTheme.colorsOf(context);
    final width = math.min(320.0, MediaQuery.sizeOf(context).width * 0.86);
    return Positioned.fill(
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => setState(() => _structureDrawerOpen = false),
              child: ColoredBox(color: c.bgOverlay),
            ),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: width,
              decoration: BoxDecoration(
                color: c.bgSurface,
                border: Border(right: BorderSide(color: c.border)),
              ),
              child: SafeArea(
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                            child: Text(
                              '结构树',
                              style: TextStyle(
                                fontFamily: AkTypography.sans,
                                fontSize: AkTypography.md,
                                fontWeight: FontWeight.w700,
                                color: c.fg,
                              ),
                            ),
                          ),
                        ),
                        AkIconButton(
                          tooltip: '关闭结构树',
                          size: AkControlSize.sm,
                          onPressed: () =>
                              setState(() => _structureDrawerOpen = false),
                          icon: Icons.close,
                        ),
                        const SizedBox(width: 6),
                      ],
                    ),
                    const AkDivider(),
                    Expanded(child: tree),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _CommandChooserDialog extends StatefulWidget {
  const _CommandChooserDialog({
    required this.insertAt,
    required this.recentTags,
  });

  final int? insertAt;
  final List<String> recentTags;

  @override
  State<_CommandChooserDialog> createState() => _CommandChooserDialogState();
}

class _CommandChooserDialogState extends State<_CommandChooserDialog> {
  final _controller = TextEditingController();
  late final FocusNode _focusNode;
  int _highlightIndex = 0;
  final _itemKeys = <String, GlobalKey>{};

  static const _groupOrder = ['文字', '画面', '镜头', '音频', '流程', '效果'];

  static String _groupOf(String tag) => switch (tag) {
    'dialogue' || 'dialog' || 'aside' || 'subtitle' => '文字',
    'background' ||
    'image' ||
    'charslot' ||
    'character' ||
    'charactercutin' => '画面',
    'backgroundtween' ||
    'imagetween' ||
    'cameraeffect' ||
    'camerashake' ||
    'focusout' ||
    'focusparam' ||
    'curtain' => '镜头',
    'playmusic' ||
    'stopmusic' ||
    'musicvolume' ||
    'playsound' ||
    'stopsound' ||
    'soundvolume' => '音频',
    'delay' ||
    'decision' ||
    'predicate' ||
    'label' ||
    'warp' ||
    'blocker' => '流程',
    _ => '效果',
  };

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _isComposing {
    final c = _controller.value.composing;
    return c.isValid && !c.isCollapsed;
  }

  (
    Map<String, List<MapEntry<String, (String, List<EditorField>)>>>,
    List<String>,
  )
  _filteredGroups(String raw) {
    final q = raw.trim().toLowerCase();
    final groups =
        <String, List<MapEntry<String, (String, List<EditorField>)>>>{
          for (final g in _groupOrder) g: [],
        };
    for (final entry in editorFields.entries) {
      if (q.isNotEmpty) {
        final label = entry.value.$1.toLowerCase();
        final tag = entry.key.toLowerCase();
        final desc = (editorCommandDescriptions[entry.key] ?? '').toLowerCase();
        final pinyin = (editorCommandPinyin[entry.key] ?? '').toLowerCase();
        if (!label.contains(q) &&
            !tag.contains(q) &&
            !desc.contains(q) &&
            !pinyin.contains(q)) {
          continue;
        }
      }
      groups.putIfAbsent(_groupOf(entry.key), () => []).add(entry);
    }
    groups.removeWhere((_, items) => items.isEmpty);
    final flat = [
      for (final items in groups.values)
        for (final entry in items) entry.key,
    ];
    return (groups, flat);
  }

  void _ensureVisible(String tag) {
    final ctx = _itemKeys[tag]?.currentContext;
    if (ctx != null) {
      Scrollable.ensureVisible(ctx, alignment: 0.5);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isComposing) return KeyEventResult.ignored;
    final (_, flat) = _filteredGroups(_controller.text);
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    if (flat.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _highlightIndex = (_highlightIndex + 1) % flat.length;
      });
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureVisible(flat[_highlightIndex.clamp(0, flat.length - 1)]),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _highlightIndex = (_highlightIndex - 1 + flat.length) % flat.length;
      });
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _ensureVisible(flat[_highlightIndex.clamp(0, flat.length - 1)]),
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final index = _highlightIndex.clamp(0, flat.length - 1);
      Navigator.pop(context, flat[index]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _confirmHighlighted() {
    final (_, flat) = _filteredGroups(_controller.text);
    if (flat.isEmpty) return;
    final index = _highlightIndex.clamp(0, flat.length - 1);
    Navigator.pop(context, flat[index]);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final query = _controller.text.trim();
    final (groups, flat) = _filteredGroups(_controller.text);
    final activeIndex = flat.isEmpty
        ? -1
        : _highlightIndex.clamp(0, flat.length - 1);
    final activeTag = activeIndex >= 0 ? flat[activeIndex] : null;
    final showRecent = query.isEmpty && widget.recentTags.isNotEmpty;

    return AkDialog(
      title: widget.insertAt == null ? '添加演出指令' : '在此之后插入',
      size: AkDialogSize.md,
      content: SizedBox(
        height: math.min(460, MediaQuery.sizeOf(context).height - 200),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkSearch(
              key: const ValueKey('command-chooser-search'),
              controller: _controller,
              focusNode: _focusNode,
              compact: true,
              hintText: '搜索名称、描述、tag 或拼音首字母…',
              onChanged: (_) => setState(() => _highlightIndex = 0),
              onSubmitted: (_) => _confirmHighlighted(),
            ),
            if (showRecent) ...[
              const SizedBox(height: 10),
              Text(
                '最近使用',
                style: AkTypography.overlineStyle.copyWith(color: c.fgMuted),
              ),
              const SizedBox(height: 6),
              AkHorizontalScroll(
                builder: (_, controller) => SingleChildScrollView(
                  key: const ValueKey('command-chooser-recent'),
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final tag in widget.recentTags)
                        if (editorFields.containsKey(tag))
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: AkChip(
                              label: editorFields[tag]!.$1,
                              tooltip:
                                  '$tag · ${editorCommandDescriptions[tag] ?? ''}',
                              onTap: () => Navigator.pop(context, tag),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 6),
            Expanded(
              child: flat.isEmpty
                  ? Center(
                      child: Text(
                        '没有匹配的指令',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                    )
                  : ListView(
                      children: [
                        for (final group in groups.entries) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 8, bottom: 4),
                            child: Text(
                              group.key,
                              style: AkTypography.overlineStyle.copyWith(
                                color: c.fgMuted,
                              ),
                            ),
                          ),
                          for (final entry in group.value)
                            Builder(
                              builder: (_) {
                                final description =
                                    editorCommandDescriptions[entry.key] ??
                                    entry.value.$1;
                                final itemKey = _itemKeys.putIfAbsent(
                                  entry.key,
                                  GlobalKey.new,
                                );
                                return Tooltip(
                                  message: '${entry.key} · $description',
                                  waitDuration: const Duration(
                                    milliseconds: 400,
                                  ),
                                  child: AkListItem(
                                    key: itemKey,
                                    dense: true,
                                    selected: entry.key == activeTag,
                                    title: Text(entry.value.$1),
                                    subtitle: Text(
                                      description,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    onTap: () =>
                                        Navigator.pop(context, entry.key),
                                  ),
                                );
                              },
                            ),
                        ],
                      ],
                    ),
            ),
          ],
        ),
      ),
      actions: [
        AkButton(
          onPressed: () => Navigator.pop(context),
          label: '取消',
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
        ),
      ],
    );
  }
}

class _GlobalSearchDialog extends StatefulWidget {
  const _GlobalSearchDialog({required this.project});

  final EditorProject project;

  @override
  State<_GlobalSearchDialog> createState() => _GlobalSearchDialogState();
}

class _GlobalSearchDialogState extends State<_GlobalSearchDialog> {
  final _controller = TextEditingController();
  late final FocusNode _focusNode;
  final _scrollController = ScrollController();
  Timer? _debounce;
  String _debouncedQuery = '';
  EditorSearchResult _result = const EditorSearchResult(
    hits: [],
    totalCount: 0,
    truncated: false,
  );
  int _highlightIndex = 0;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _scrollController.dispose();
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  bool get _isComposing {
    final c = _controller.value.composing;
    return c.isValid && !c.isCollapsed;
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() {
        _debouncedQuery = '';
        _result = const EditorSearchResult(
          hits: [],
          totalCount: 0,
          truncated: false,
        );
        _highlightIndex = 0;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      setState(() {
        _debouncedQuery = value;
        _result = searchProjectContent(widget.project, value);
        _highlightIndex = 0;
      });
    });
  }

  void _scrollToHighlight() {
    if (!_scrollController.hasClients) return;
    const approxExtent = 54.0;
    final target = (_highlightIndex * approxExtent).clamp(
      0.0,
      _scrollController.position.maxScrollExtent,
    );
    _scrollController.jumpTo(target);
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_isComposing) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    final hits = _result.hits;
    if (hits.isEmpty) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.arrowDown) {
      setState(() {
        _highlightIndex = (_highlightIndex + 1) % hits.length;
      });
      _scrollToHighlight();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      setState(() {
        _highlightIndex = (_highlightIndex - 1 + hits.length) % hits.length;
      });
      _scrollToHighlight();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final index = _highlightIndex.clamp(0, hits.length - 1);
      Navigator.pop(context, hits[index]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _confirmHighlighted() {
    final raw = _controller.text;
    if (raw != _debouncedQuery) {
      _debounce?.cancel();
      _debouncedQuery = raw;
      _result = searchProjectContent(widget.project, raw);
      _highlightIndex = 0;
    }
    if (_result.hits.isEmpty) return;
    Navigator.pop(
      context,
      _result.hits[_highlightIndex.clamp(0, _result.hits.length - 1)],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final hits = _result.hits;
    final activeIndex = hits.isEmpty
        ? -1
        : _highlightIndex.clamp(0, hits.length - 1);
    return AkDialog(
      title: '全局搜索',
      size: AkDialogSize.lg,
      content: SizedBox(
        height: math.min(440, MediaQuery.sizeOf(context).height - 200),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AkSearch(
              key: const ValueKey('global-search-input'),
              controller: _controller,
              focusNode: _focusNode,
              compact: true,
              hintText: '搜索内容，支持 说话人: / tag: / 备注: 前缀…',
              onChanged: _onQueryChanged,
              onSubmitted: (_) => _confirmHighlighted(),
            ),
            if (_debouncedQuery.trim().isNotEmpty && hits.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  _result.truncated
                      ? '显示前 ${hits.length} 条 / 共 ${_result.totalCount} 处匹配'
                      : '共 ${_result.totalCount} 处匹配',
                  key: const ValueKey('global-search-summary'),
                  style: AkTypography.tabular.copyWith(
                    fontSize: AkTypography.overline,
                    color: _result.truncated ? c.warning : c.fgMuted,
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Expanded(
              child: _controller.text.trim().isEmpty
                  ? Center(
                      child: Text(
                        '输入关键词快速定位幕、分镜或指令',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                    )
                  : _debouncedQuery.trim().isEmpty
                  ? Center(
                      child: Text(
                        '搜索中…',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                    )
                  : hits.isEmpty
                  ? Center(
                      child: Text(
                        '没有找到匹配内容',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scrollController,
                      itemCount: hits.length,
                      itemBuilder: (_, i) {
                        final item = hits[i];
                        return AkListItem(
                          dense: true,
                          selected: i == activeIndex,
                          leading: AkTag(item.kind, tone: AkTagTone.accentSoft),
                          title: Text(
                            item.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            item.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onTap: () => Navigator.pop(context, item),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        AkButton(
          onPressed: () => Navigator.pop(context),
          label: '关闭',
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
        ),
      ],
    );
  }
}

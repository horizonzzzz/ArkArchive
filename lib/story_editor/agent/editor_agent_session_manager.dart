import 'dart:async';
// ignore_for_file: prefer_initializing_formals

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_bridge.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 后台剧情助手任务状态，用于跨作品徽标、状态条与通知排序。
enum AgentBackgroundTaskState { running, awaitingConfirm, completed, failed }

/// 单个作品的后台剧情助手任务摘要。
@immutable
class AgentBackgroundTaskInfo {
  const AgentBackgroundTaskInfo({
    required this.projectId,
    required this.projectTitle,
    required this.state,
    required this.statusLabel,
    required this.activeConversationTitle,
    required this.updatedAt,
  });

  final String projectId;
  final String projectTitle;
  final AgentBackgroundTaskState state;
  final String statusLabel;
  final String activeConversationTitle;
  final DateTime updatedAt;

  AgentBackgroundTaskInfo copyWith({
    String? projectId,
    String? projectTitle,
    AgentBackgroundTaskState? state,
    String? statusLabel,
    String? activeConversationTitle,
    DateTime? updatedAt,
  }) => AgentBackgroundTaskInfo(
    projectId: projectId ?? this.projectId,
    projectTitle: projectTitle ?? this.projectTitle,
    state: state ?? this.state,
    statusLabel: statusLabel ?? this.statusLabel,
    activeConversationTitle:
        activeConversationTitle ?? this.activeConversationTitle,
    updatedAt: updatedAt ?? this.updatedAt,
  );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AgentBackgroundTaskInfo &&
          other.projectId == projectId &&
          other.projectTitle == projectTitle &&
          other.state == state &&
          other.statusLabel == statusLabel &&
          other.activeConversationTitle == activeConversationTitle &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    projectId,
    projectTitle,
    state,
    statusLabel,
    activeConversationTitle,
    updatedAt,
  );
}

/// 按作品 ID 隔离的后台剧情助手会话池。
///
/// 切换作品或离开编辑器时仅回收空闲会话，运行中与等待用户确认的会话会继续保留。
class EditorAgentSessionManager extends ChangeNotifier {
  EditorAgentSessionManager({
    required EditorAgentBridge Function(
      String projectId,
      EditorAgentSessionManager manager,
    )
    bridgeFactory,
    bool Function(String projectId)? isProjectAgentVisible,
    void Function(AgentBackgroundTaskInfo info)? onBackgroundEvent,
    int maxConcurrentRunning = 3,
  }) : assert(maxConcurrentRunning >= 1),
       _bridgeFactory = bridgeFactory,
       _isProjectAgentVisible = isProjectAgentVisible,
       _onBackgroundEvent = onBackgroundEvent,
       _maxConcurrentRunning = maxConcurrentRunning;

  final EditorAgentBridge Function(
    String projectId,
    EditorAgentSessionManager manager,
  )
  _bridgeFactory;
  final bool Function(String projectId)? _isProjectAgentVisible;
  final void Function(AgentBackgroundTaskInfo info)? _onBackgroundEvent;
  final int _maxConcurrentRunning;

  final Map<String, EditorAgentBridge> _sessions =
      <String, EditorAgentBridge>{};
  final Map<String, VoidCallback> _listeners = <String, VoidCallback>{};
  final Map<String, BuiltinAgentRunState> _lastObservedRunState =
      <String, BuiltinAgentRunState>{};
  final Map<String, AgentBackgroundTaskInfo> _terminalNotices =
      <String, AgentBackgroundTaskInfo>{};
  final Map<String, String> _projectTitles = <String, String>{};
  final Map<String, String> _lastObservedBridgeTitle = <String, String>{};
  // 记录活跃任务最近一次实质状态变更时间，避免每次查询生成新时间戳导致无意义刷新。
  final Map<String, _ActiveTaskSnapshot> _activeSnapshots =
      <String, _ActiveTaskSnapshot>{};
  final Set<String> _pendingPruneIds = <String>{};

  String? _focusedProjectId;
  bool _disposed = false;

  String? get focusedProjectId => _focusedProjectId;
  int get maxConcurrentRunning => _maxConcurrentRunning;

  int get runningCount =>
      _sessions.values.where((bridge) => bridge.isActiveInBackground).length;

  bool get hasActiveTasks =>
      _sessions.values.any((bridge) => bridge.isActiveInBackground);

  bool canStartRun(String projectId) {
    if (_sessions[projectId]?.isActiveInBackground == true) return true;
    return runningCount < _maxConcurrentRunning;
  }

  String? startRunBlockedReason(String projectId) {
    if (canStartRun(projectId)) return null;
    return '同时运行的剧情助手已达上限（最多 $_maxConcurrentRunning 个），请等待或停止其他作品的助手后再试';
  }

  EditorAgentBridge? bridgeFor(String projectId) => _sessions[projectId];

  bool isProjectActive(String projectId) =>
      _sessions[projectId]?.isActiveInBackground ?? false;

  /// 获取或创建指定作品的会话桥接器；切走时绝不中断正在运行或待确认的任务。
  EditorAgentBridge acquire(
    EditorProject project, {
    bool clearNoticeOnAcquire = false,
  }) {
    final projectId = project.id;
    _focusedProjectId = projectId;
    _projectTitles[projectId] = project.title;

    final existing = _sessions[projectId];
    if (existing != null) {
      if (clearNoticeOnAcquire || _isVisible(projectId)) {
        _terminalNotices.remove(projectId);
      }
      if (existing.boundProjectId != projectId) {
        unawaited(existing.bindProject(project));
      } else if (!existing.isSameProjectSnapshot(project) &&
          !existing.isActiveInBackground &&
          existing.workspace?.projectId == projectId) {
        existing.syncManualProject(project);
      }
      _pruneIdleSessions();
      if (!_disposed) notifyListeners();
      return existing;
    }

    if (clearNoticeOnAcquire || _isVisible(projectId)) {
      _terminalNotices.remove(projectId);
    }
    final bridge = _bridgeFactory(projectId, this);
    _sessions[projectId] = bridge;
    _lastObservedRunState[projectId] = bridge.runState;
    _lastObservedBridgeTitle[projectId] = bridge.boundProjectTitle;
    void listener() => _onBridgeChanged(projectId);
    _listeners[projectId] = listener;
    bridge.addListener(listener);
    unawaited(bridge.bindProject(project));
    _pruneIdleSessions();
    if (!_disposed) notifyListeners();
    return bridge;
  }

  void setFocusedProject(String? projectId) {
    _focusedProjectId = projectId;
    _pruneIdleSessions();
    if (!_disposed) notifyListeners();
  }

  /// 在切换页签、开关助手面板或切换作品后调用，用于清理可见通知与空闲会话。
  void syncVisibility() {
    if (_disposed) return;
    final noticeIds = List<String>.of(_terminalNotices.keys);
    for (final id in noticeIds) {
      if (_isVisible(id)) {
        _terminalNotices.remove(id);
      }
    }
    _pruneIdleSessions();
    notifyListeners();
  }

  void dismissNotice(String projectId) {
    _terminalNotices.remove(projectId);
    _pruneIdleSessions();
    if (!_disposed) notifyListeners();
  }

  void updateProjectTitle(String projectId, String title) {
    _projectTitles[projectId] = title;
    _sessions[projectId]?.updateBoundProjectTitle(title);
    final notice = _terminalNotices[projectId];
    if (notice != null && notice.projectTitle != title) {
      _terminalNotices[projectId] = notice.copyWith(projectTitle: title);
    }
    final snapshot = _activeSnapshots[projectId];
    if (snapshot != null && snapshot.info.projectTitle != title) {
      _activeSnapshots[projectId] = _ActiveTaskSnapshot(
        info: snapshot.info.copyWith(projectTitle: title),
      );
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> stopAndDispose(String projectId) async {
    _terminalNotices.remove(projectId);
    _projectTitles.remove(projectId);
    _lastObservedBridgeTitle.remove(projectId);
    _lastObservedRunState.remove(projectId);
    _activeSnapshots.remove(projectId);
    _pendingPruneIds.remove(projectId);
    if (_focusedProjectId == projectId) {
      _focusedProjectId = null;
    }
    _removeAndDisposeSession(projectId);
    if (!_disposed) notifyListeners();
  }

  Future<void> stopAndDisposeAll() async {
    _terminalNotices.clear();
    _projectTitles.clear();
    _lastObservedBridgeTitle.clear();
    _lastObservedRunState.clear();
    _activeSnapshots.clear();
    _pendingPruneIds.clear();
    _focusedProjectId = null;
    final ids = List<String>.of(_sessions.keys);
    for (final id in ids) {
      _removeAndDisposeSession(id);
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> refreshAiSettings() async {
    final bridges = List<EditorAgentBridge>.of(_sessions.values);
    await Future.wait(bridges.map((bridge) => bridge.refreshAiSettings()));
  }

  AgentBackgroundTaskInfo? taskForProject(String projectId) {
    final bridge = _sessions[projectId];
    if (bridge != null && bridge.isActiveInBackground) {
      return _buildOrReuseActiveTaskInfo(projectId, bridge);
    }
    return _terminalNotices[projectId];
  }

  List<AgentBackgroundTaskInfo> activeTasks({bool excludeVisible = true}) {
    final items = <AgentBackgroundTaskInfo>[];
    final seen = <String>{};
    for (final entry in _sessions.entries) {
      final projectId = entry.key;
      final bridge = entry.value;
      if (!bridge.isActiveInBackground) continue;
      if (excludeVisible && _isVisible(projectId)) continue;
      items.add(_buildOrReuseActiveTaskInfo(projectId, bridge));
      seen.add(projectId);
    }
    for (final entry in _terminalNotices.entries) {
      final projectId = entry.key;
      if (seen.contains(projectId)) continue;
      if (excludeVisible && _isVisible(projectId)) continue;
      items.add(entry.value);
    }
    items.sort((a, b) {
      final byPriority = _statePriority(a.state).compareTo(
        _statePriority(b.state),
      );
      if (byPriority != 0) return byPriority;
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      if (byTime != 0) return byTime;
      return a.projectId.compareTo(b.projectId);
    });
    return items;
  }

  bool _isVisible(String projectId) =>
      _isProjectAgentVisible?.call(projectId) ?? false;

  void _onBridgeChanged(String projectId) {
    if (_disposed) return;
    final bridge = _sessions[projectId];
    if (bridge == null) return;

    final title = bridge.boundProjectTitle;
    final prevBridgeTitle = _lastObservedBridgeTitle[projectId];
    if (title != prevBridgeTitle) {
      _lastObservedBridgeTitle[projectId] = title;
      if (title.isNotEmpty) {
        _projectTitles[projectId] = title;
      }
    }

    final prev = _lastObservedRunState[projectId];
    final next = bridge.runState;
    _lastObservedRunState[projectId] = next;

    AgentBackgroundTaskInfo? backgroundEvent;
    if (bridge.isActiveInBackground) {
      _terminalNotices.remove(projectId);
      final info = _buildOrReuseActiveTaskInfo(projectId, bridge);
      final enteredAwaiting =
          _isAwaitingState(next) && (prev == null || !_isAwaitingState(prev));
      if (enteredAwaiting && !_isVisible(projectId)) {
        backgroundEvent = info;
      }
    } else {
      _activeSnapshots.remove(projectId);
      final wasActive = prev != null && _isRunningOrAwaiting(prev);
      final isTerminal =
          next == BuiltinAgentRunState.completed ||
          next == BuiltinAgentRunState.failed;
      if (wasActive && isTerminal) {
        if (!_isVisible(projectId)) {
          final info = AgentBackgroundTaskInfo(
            projectId: projectId,
            projectTitle: _resolveTitle(projectId, bridge),
            state: next == BuiltinAgentRunState.completed
                ? AgentBackgroundTaskState.completed
                : AgentBackgroundTaskState.failed,
            statusLabel: next == BuiltinAgentRunState.completed
                ? '已完成'
                : '运行失败',
            activeConversationTitle: bridge.activeConversationTitle,
            updatedAt: DateTime.now(),
          );
          _terminalNotices[projectId] = info;
          backgroundEvent = info;
        } else {
          _terminalNotices.remove(projectId);
        }
      }
      if (projectId != _focusedProjectId) {
        // 延后到微任务销毁，避免在 bridge.notifyListeners 迭代栈内直接 dispose 引发重入异常。
        _schedulePrune(projectId);
      }
    }

    if (backgroundEvent != null) {
      _onBackgroundEvent?.call(backgroundEvent);
    }
    if (!_disposed) notifyListeners();
  }

  AgentBackgroundTaskInfo _buildOrReuseActiveTaskInfo(
    String projectId,
    EditorAgentBridge bridge,
  ) {
    final state = _isAwaitingState(bridge.runState)
        ? AgentBackgroundTaskState.awaitingConfirm
        : AgentBackgroundTaskState.running;
    final statusLabel = bridge.runState == BuiltinAgentRunState.running ||
            _isAwaitingState(bridge.runState)
        ? bridge.statusLabel
        : '正在准备发送';
    final projectTitle = _resolveTitle(projectId, bridge);
    final conversationTitle = bridge.activeConversationTitle;

    final cached = _activeSnapshots[projectId];
    if (cached != null &&
        cached.info.state == state &&
        cached.info.statusLabel == statusLabel &&
        cached.info.projectTitle == projectTitle &&
        cached.info.activeConversationTitle == conversationTitle) {
      return cached.info;
    }
    final info = AgentBackgroundTaskInfo(
      projectId: projectId,
      projectTitle: projectTitle,
      state: state,
      statusLabel: statusLabel,
      activeConversationTitle: conversationTitle,
      updatedAt: DateTime.now(),
    );
    _activeSnapshots[projectId] = _ActiveTaskSnapshot(info: info);
    return info;
  }

  String _resolveTitle(String projectId, EditorAgentBridge bridge) {
    final override = _projectTitles[projectId];
    if (override != null && override.isNotEmpty) return override;
    return bridge.boundProjectTitle;
  }

  void _pruneIdleSessions() {
    final toRemove = <String>[];
    for (final entry in _sessions.entries) {
      final projectId = entry.key;
      if (projectId == _focusedProjectId) continue;
      if (!entry.value.isActiveInBackground) {
        toRemove.add(projectId);
      }
    }
    for (final projectId in toRemove) {
      _removeAndDisposeSession(projectId);
    }
  }

  void _schedulePrune(String projectId) {
    if (!_pendingPruneIds.add(projectId)) return;
    scheduleMicrotask(() {
      _pendingPruneIds.remove(projectId);
      if (_disposed || projectId == _focusedProjectId) return;
      final current = _sessions[projectId];
      if (current == null || current.isActiveInBackground) return;
      _removeAndDisposeSession(projectId);
      if (!_disposed) notifyListeners();
    });
  }

  void _removeAndDisposeSession(String projectId) {
    final bridge = _sessions.remove(projectId);
    final listener = _listeners.remove(projectId);
    _lastObservedRunState.remove(projectId);
    _lastObservedBridgeTitle.remove(projectId);
    _activeSnapshots.remove(projectId);
    if (bridge == null) return;
    if (listener != null) {
      bridge.removeListener(listener);
    }
    try {
      bridge.stop();
    } catch (_) {}
    bridge.dispose();
  }

  static bool _isAwaitingState(BuiltinAgentRunState state) =>
      state == BuiltinAgentRunState.awaitingImageConfirmation ||
      state == BuiltinAgentRunState.awaitingAttachmentConfirmation;

  static bool _isRunningOrAwaiting(BuiltinAgentRunState state) =>
      state == BuiltinAgentRunState.running || _isAwaitingState(state);

  static int _statePriority(AgentBackgroundTaskState state) => switch (state) {
    AgentBackgroundTaskState.awaitingConfirm => 0,
    AgentBackgroundTaskState.running => 1,
    AgentBackgroundTaskState.failed => 2,
    AgentBackgroundTaskState.completed => 3,
  };

  @override
  void dispose() {
    _disposed = true;
    _terminalNotices.clear();
    _projectTitles.clear();
    _lastObservedBridgeTitle.clear();
    _lastObservedRunState.clear();
    _activeSnapshots.clear();
    _pendingPruneIds.clear();
    _focusedProjectId = null;
    final ids = List<String>.of(_sessions.keys);
    for (final id in ids) {
      _removeAndDisposeSession(id);
    }
    super.dispose();
  }
}

class _ActiveTaskSnapshot {
  const _ActiveTaskSnapshot({required this.info});

  final AgentBackgroundTaskInfo info;
}

/// 顶层导航壳与编辑器页面之间的后台任务通信句柄。
class EditorAgentHostHandle extends ChangeNotifier {
  List<AgentBackgroundTaskInfo> _tasks = const <AgentBackgroundTaskInfo>[];
  bool _hasRunningTasks = false;

  Object? _handlerOwner;
  void Function(String projectId)? _onOpenProject;
  Future<void> Function(String projectId)? _onStopProject;
  void Function(String projectId)? _onDismissNotice;
  Future<void> Function()? _onStopAll;
  String? _pendingOpenProjectId;

  List<AgentBackgroundTaskInfo> get tasks =>
      List<AgentBackgroundTaskInfo>.unmodifiable(_tasks);
  int get navBadgeCount => _tasks.length;
  bool get hasRunningTasks => _hasRunningTasks;

  void publishTasks(
    List<AgentBackgroundTaskInfo> next, {
    required bool hasRunning,
  }) {
    if (_hasRunningTasks == hasRunning && listEquals(_tasks, next)) return;
    _tasks = List<AgentBackgroundTaskInfo>.unmodifiable(next);
    _hasRunningTasks = hasRunning;
    notifyListeners();
  }

  void attachHandlers({
    Object? owner,
    required void Function(String projectId) onOpenProject,
    required Future<void> Function(String projectId) onStopProject,
    required void Function(String projectId) onDismissNotice,
    required Future<void> Function() onStopAll,
  }) {
    _handlerOwner = owner;
    _onOpenProject = onOpenProject;
    _onStopProject = onStopProject;
    _onDismissNotice = onDismissNotice;
    _onStopAll = onStopAll;

    final pending = _pendingOpenProjectId;
    _pendingOpenProjectId = null;
    if (pending != null) {
      onOpenProject(pending);
    }
  }

  void detachHandlers(Object owner) {
    // 防止旧 State 卸载时误清掉新 State 已经接管的回调。
    if (_handlerOwner != null && !identical(_handlerOwner, owner)) return;
    _handlerOwner = null;
    _onOpenProject = null;
    _onStopProject = null;
    _onDismissNotice = null;
    _onStopAll = null;
  }

  void requestOpenProject(String projectId) {
    final handler = _onOpenProject;
    if (handler != null) {
      handler(projectId);
      return;
    }
    _pendingOpenProjectId = projectId;
  }

  Future<void> requestStopProject(String projectId) async {
    final handler = _onStopProject;
    if (handler != null) {
      await handler(projectId);
    }
  }

  void requestDismissNotice(String projectId) {
    _onDismissNotice?.call(projectId);
  }

  Future<void> requestStopAll() async {
    final handler = _onStopAll;
    if (handler != null) {
      await handler();
    }
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'mcp_auth.dart';

/// MCP 工具定义，字段与 MCP `tools/list` 返回的 Tool 对象一致。
class McpToolDefinition {
  const McpToolDefinition({
    required this.name,
    required this.description,
    required this.inputSchema,
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;

  Map<String, Object?> toJson() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };
}

/// 允许通过 MCP 返回给客户端的图片内容。
class McpImageContent {
  const McpImageContent({
    required this.bytes,
    required this.mimeType,
    this.label,
  });

  final Uint8List bytes;
  final String mimeType;
  final String? label;
}

/// 工具执行结果；MCP 服务端会将其转换为标准 `CallToolResult`。
class McpToolCallResult {
  const McpToolCallResult({
    this.payload = const {},
    this.text,
    this.images = const [],
    this.isError = false,
  });

  final Map<String, Object?> payload;
  final String? text;
  final List<McpImageContent> images;
  final bool isError;
}

/// 展示在 MCP `story_status` 与作品选择中的作品摘要。
class McpProjectSummary {
  const McpProjectSummary({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.sceneCount,
    required this.beatCount,
    this.isCurrentlyOpenInEditor = false,
  });

  final String id;
  final String title;
  final bool isCurrentlyOpenInEditor;
  final DateTime updatedAt;
  final int sceneCount;
  final int beatCount;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'isCurrentlyOpenInEditor': isCurrentlyOpenInEditor,
    'updatedAt': updatedAt.toIso8601String(),
    'sceneCount': sceneCount,
    'beatCount': beatCount,
  };
}

/// 在途请求取消令牌，用于响应 MCP `notifications/cancelled`。
class McpCancelToken {
  final Completer<void> _cancelled = Completer<void>();
  final Set<void Function()> _listeners = {};
  String? _reason;

  bool get isCancelled => _cancelled.isCompleted;
  String? get cancelReason => _reason;
  Future<void> get whenCancelled => _cancelled.future;

  void cancel([String? reason]) {
    if (_cancelled.isCompleted) return;
    _reason = reason ?? 'request cancelled';
    _cancelled.complete();
    final listeners = _listeners.toList(growable: false);
    _listeners.clear();
    for (final listener in listeners) {
      try {
        listener();
      } on Object {
        // 取消回调只做尽力清理，单个回调失败不应阻断其他回调。
      }
    }
  }

  void addListener(void Function() listener) {
    if (isCancelled) {
      try {
        listener();
      } on Object {
        // 同上，取消后的立即回调同样隔离异常。
      }
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  /// 供宿主在执行步骤之间主动检查取消状态。
  void ensureNotCancelled() {
    if (isCancelled) {
      throw McpToolError(
        code: 'CANCELLED',
        message: _reason ?? '请求已取消',
        retryable: false,
      );
    }
  }
}

/// 结构化的工具错误；MCP 服务端会将其包装成 `isError: true` 的工具结果。
class McpToolError implements Exception {
  const McpToolError({
    required this.code,
    required this.message,
    this.hint,
    this.retryable = false,
    this.details,
  });

  final String code;
  final String message;
  final String? hint;
  final bool retryable;
  final Map<String, Object?>? details;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    if (hint != null && hint!.isNotEmpty) 'hint': hint,
    'retryable': retryable,
    if (details != null && details!.isNotEmpty) 'details': details,
  };

  @override
  String toString() => 'McpToolError($code): $message';
}

/// MCP 服务端与剧情编辑器宿主之间的适配契约。
///
/// Wave 2 会把 `StoryLauncher`、`StoryEditorPage` 与共享工具层注入到实现中；
/// MCP 模块本身只依赖该接口，不直接持有编辑器状态。
abstract class McpHostAdapter {
  /// 通过 MCP `initialize.instructions` 与 `prompts/get` 返回的创作规范。
  String get serverInstructions;

  Future<List<McpProjectSummary>> listProjects();

  /// 当前在剧情编辑器打开的作品 ID；没有打开时返回 null。
  String? get activeEditorProjectId;

  /// 内置剧情助手是否正在该作品上运行；运行期间拒绝外部 MCP 写入。
  bool isBuiltinAgentRunning(String projectId);

  /// 宿主是否提供了可检索的考据资料库。
  bool get hasLore;

  /// 返回与内置助手一致的共享工具定义（不包含 MCP 宿主控制工具）。
  List<McpToolDefinition> listSharedTools({
    required bool canWrite,
    required bool hasLore,
  });

  Future<McpToolCallResult> executeSharedTool({
    required String projectId,
    required McpClientSession session,
    required String toolName,
    required Map<String, Object?> arguments,
    required bool allowImages,
    required McpCancelToken cancelToken,
  });

  /// 未绑定具体作品时执行只读考据工具（`lore_search` / `lore_read`）。
  Future<McpToolCallResult> executeGlobalLoreTool({
    required String toolName,
    required Map<String, Object?> arguments,
    required McpCancelToken cancelToken,
  });

  /// 以只读方式打开并绑定作品工作区会话，不抢占写租约，也不开启编辑回合。
  ///
  /// 返回内容建议包含 `revision`、作品概览与权限状态；服务端会自动附加
  /// `projectId`、`boundProjectId` 与 `canWrite`。
  Future<Map<String, Object?>> openProjectSession({
    required String projectId,
    required McpClientSession session,
    required bool canWrite,
  });

  Future<void> releaseProjectSession({
    required String projectId,
    required McpClientSession session,
  });

  /// 为已登记的编辑回合获取或更新工作区写租约。
  Future<Map<String, Object?>> beginEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  });

  /// 结束编辑回合并释放工作区写租约，归还给 `manual`。
  Future<Map<String, Object?>> endEditSession({
    required String projectId,
    required McpClientSession session,
    required McpEditSession edit,
  });
  Future<McpToolCallResult> importAuthorizedFile({
    required String projectId,
    required McpClientSession session,
    required File verifiedFile,
    String? displayName,
  });

  Future<McpToolCallResult> undoLastBatch({
    required String projectId,
    required McpClientSession session,
    int? expectedBaseRevision,
  });

  Future<Map<String, Object?>> focusTarget({
    required String projectId,
    String? sceneRef,
    String? beatRef,
    String? commandRef,
  });
}

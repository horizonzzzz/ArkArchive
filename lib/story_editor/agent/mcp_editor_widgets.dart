import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_settings_panel.dart';
import 'package:material_ui/material_ui.dart';

/// 编辑器顶栏的紧凑 MCP 状态图标按钮，点击打开当前作品快捷授权弹窗。
class McpEditorToolbarChip extends StatelessWidget {
  const McpEditorToolbarChip({
    super.key,
    required this.isAuthorized,
    this.hasActiveSession = false,
    this.serviceEnabled = true,
    this.onPressed,
  });

  final bool isAuthorized;
  final bool hasActiveSession;
  final bool serviceEnabled;
  final VoidCallback? onPressed;

  String get _tooltip {
    if (hasActiveSession) return 'MCP 外部编辑中（点击管理）';
    if (!serviceEnabled) return 'MCP 未启用（点击查看）';
    if (!isAuthorized) return 'MCP 未授权当前作品（点击授权）';
    return 'MCP 已授权当前作品（点击管理）';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final button = AkIconButton(
      key: const Key('mcp-editor-toolbar-chip'),
      icon: Icons.hub_outlined,
      tooltip: _tooltip,
      size: AkControlSize.sm,
      selected: isAuthorized || hasActiveSession,
      onPressed: onPressed,
    );
    if (!hasActiveSession) return button;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        Positioned(
          top: 2,
          right: 2,
          child: IgnorePointer(
            child: AkPulseDot(color: c.warning, size: 6, active: true),
          ),
        ),
      ],
    );
  }
}

/// 当前作品的一键 MCP 授权弹窗。
///
/// 弹窗内部保留本地授权状态以便立即反馈；持久化由调用方回调完成。
Future<void> showMcpProjectAuthDialog({
  required BuildContext context,
  required String projectId,
  required String projectTitle,
  required AiMcpConfig config,
  required McpServerRuntimeState runtimeState,
  List<McpActiveSessionView> activeSessions = const [],
  ValueChanged<String>? onAuthorizeProject,
  ValueChanged<String>? onRevokeProject,
  ValueChanged<String>? onStopAndTakeOverSession,
  VoidCallback? onOpenMcpSettings,
}) {
  return showAkDialog<void>(
    context: context,
    builder: (_) => _McpProjectAuthDialog(
      projectId: projectId,
      projectTitle: projectTitle,
      config: config,
      runtimeState: runtimeState,
      activeSessions: activeSessions,
      onAuthorizeProject: onAuthorizeProject,
      onRevokeProject: onRevokeProject,
      onStopAndTakeOverSession: onStopAndTakeOverSession,
      onOpenMcpSettings: onOpenMcpSettings,
    ),
  );
}

class _McpProjectAuthDialog extends StatefulWidget {
  const _McpProjectAuthDialog({
    required this.projectId,
    required this.projectTitle,
    required this.config,
    required this.runtimeState,
    required this.activeSessions,
    required this.onAuthorizeProject,
    required this.onRevokeProject,
    required this.onStopAndTakeOverSession,
    required this.onOpenMcpSettings,
  });

  final String projectId;
  final String projectTitle;
  final AiMcpConfig config;
  final McpServerRuntimeState runtimeState;
  final List<McpActiveSessionView> activeSessions;
  final ValueChanged<String>? onAuthorizeProject;
  final ValueChanged<String>? onRevokeProject;
  final ValueChanged<String>? onStopAndTakeOverSession;
  final VoidCallback? onOpenMcpSettings;

  @override
  State<_McpProjectAuthDialog> createState() => _McpProjectAuthDialogState();
}

class _McpProjectAuthDialogState extends State<_McpProjectAuthDialog> {
  late AiMcpConfig _config = widget.config;

  String get _projectId => widget.projectId.trim();

  bool get _authorized => _config.isProjectAuthorized(_projectId);

  void _grant() {
    setState(() {
      _config = _config.withProjectGrant(_projectId);
    });
    widget.onAuthorizeProject?.call(_projectId);
  }

  void _revoke() {
    setState(() {
      _config = _config.withoutProjectGrant(_projectId);
    });
    widget.onRevokeProject?.call(_projectId);
  }

  void _openSettings() {
    Navigator.of(context).pop();
    widget.onOpenMcpSettings?.call();
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final (statusLabel, statusTone) = switch (widget.runtimeState) {
      McpServerRuntimeState.stopped => ('未启用', AkTagTone.subtle),
      McpServerRuntimeState.starting => ('启动中', AkTagTone.warningSoft),
      McpServerRuntimeState.running => ('运行中', AkTagTone.successSoft),
      McpServerRuntimeState.error => ('异常', AkTagTone.dangerSoft),
    };
    final sessions = widget.activeSessions
        .where((session) => session.boundProjectId == _projectId)
        .toList(growable: false);
    return AkDialog(
      title: 'MCP 作品授权',
      subtitle: widget.projectTitle,
      size: AkDialogSize.sm,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                '服务状态',
                style: TextStyle(color: c.fgSecondary, fontSize: 12),
              ),
              const SizedBox(width: AkSpacing.s2),
              AkTag(statusLabel, tone: statusTone),
            ],
          ),
          if (!_config.enabled) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: '桌面 MCP 服务尚未启用，外部客户端暂时无法连接。',
              tone: AkNoticeTone.warning,
              trailing: AkButton(
                key: const Key('mcp-auth-dialog-go-settings-notice'),
                label: '前往设置',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: _openSettings,
              ),
            ),
          ],
          const SizedBox(height: AkSpacing.s3),
          AkListItem(
            title: Text('授权当前作品「${widget.projectTitle}」'),
            subtitle: const Text('开启后外部 MCP 客户端可读取此作品，并在开启编辑回合后修改内容。'),
            trailing: AkSwitch(
              key: const Key('mcp-auth-dialog-toggle'),
              value: _authorized,
              semanticLabel: '授权当前作品',
              onChanged: (value) {
                if (value) {
                  _grant();
                } else {
                  _revoke();
                }
              },
            ),
          ),
          if (sessions.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s3),
            Text(
              '绑定本作品的外部会话',
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AkSpacing.s1),
            for (var i = 0; i < sessions.length; i++) ...[
              if (i > 0) const AkDivider(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AkSpacing.s2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Wrap(
                      spacing: AkSpacing.s2,
                      runSpacing: AkSpacing.s1,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          sessions[i].clientName,
                          style: TextStyle(
                            color: c.fg,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        AkTag(
                          sessions[i].isEditing ? '编辑中' : '已连接',
                          tone: sessions[i].isEditing
                              ? AkTagTone.warningSoft
                              : AkTagTone.subtle,
                        ),
                        AkTag(
                          '已写 ${sessions[i].writeCount} 次',
                          tone: AkTagTone.outline,
                          tactical: true,
                        ),
                      ],
                    ),
                    if (sessions[i].isEditing) ...[
                      const SizedBox(height: AkSpacing.s2),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: AkButton(
                          key: Key(
                            'mcp-auth-dialog-takeover-${sessions[i].sessionId}',
                          ),
                          label: '停止并接管',
                          variant: AkButtonVariant.outline,
                          size: AkControlSize.sm,
                          onPressed: () => widget.onStopAndTakeOverSession?.call(
                            sessions[i].sessionId,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
        ],
      ),
      actions: [
        AkButton(
          label: '关闭',
          variant: AkButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('mcp-auth-dialog-open-settings'),
          label: '前往完整 MCP 设置',
          variant: AkButtonVariant.outline,
          onPressed: _openSettings,
        ),
      ],
    );
  }
}

/// 编辑器顶栏下方的外部 MCP 协作横幅。
///
/// 当外部会话正在当前作品上执行编辑回合时展示。
class McpActiveCollaborationBanner extends StatelessWidget {
  const McpActiveCollaborationBanner({
    super.key,
    required this.clientName,
    required this.writeCount,
    this.canWrite = true,
    this.editReason = '',
    this.onStopAndTakeOver,
  });

  final String clientName;
  final int writeCount;
  final bool canWrite;
  final String editReason;
  final VoidCallback? onStopAndTakeOver;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final reason = editReason.trim();
    final label = '$clientName 外部编辑中，已提交 $writeCount 步';
    final text = reason.isEmpty ? label : '$label · $reason';
    return Container(
      key: const Key('mcp-collaboration-banner'),
      padding: const EdgeInsets.symmetric(
        horizontal: AkSpacing.s3,
        vertical: AkSpacing.s2,
      ),
      decoration: BoxDecoration(
        color: c.warningBg,
        border: Border(
          left: BorderSide(color: c.warning, width: AkSpacing.barW),
          bottom: BorderSide(color: c.borderSubtle),
        ),
      ),
      child: Row(
        children: [
          AkPulseDot(color: c.warning, size: 7, active: true),
          const SizedBox(width: AkSpacing.s2),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.fg,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AkSpacing.s2),
          AkButton(
            key: const Key('mcp-collaboration-takeover'),
            label: '停止并接管',
            variant: AkButtonVariant.outline,
            size: AkControlSize.sm,
            onPressed: onStopAndTakeOver,
          ),
        ],
      ),
    );
  }
}

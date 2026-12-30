import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_settings_panel.dart';
import 'package:material_ui/material_ui.dart';

/// 编辑器顶栏的紧凑 MCP 状态胶囊，点击打开当前作品快捷授权弹窗。
class McpEditorToolbarChip extends StatelessWidget {
  const McpEditorToolbarChip({
    super.key,
    required this.isAuthorized,
    required this.canWrite,
    this.hasActiveSession = false,
    this.serviceEnabled = true,
    this.onPressed,
  });

  final bool isAuthorized;
  final bool canWrite;
  final bool hasActiveSession;
  final bool serviceEnabled;
  final VoidCallback? onPressed;

  String get _label {
    if (hasActiveSession) return 'MCP 外部编辑中';
    if (!serviceEnabled) return 'MCP 未启用';
    if (!isAuthorized) return 'MCP 未授权';
    return canWrite ? 'MCP 可写' : 'MCP 只读';
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    if (hasActiveSession) {
      return AkButton(
        key: const Key('mcp-editor-toolbar-chip'),
        onPressed: onPressed,
        variant: AkButtonVariant.outline,
        size: AkControlSize.sm,
        tooltip: '查看 MCP 作品授权',
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AkPulseDot(color: c.warning, size: 7, active: true),
            const SizedBox(width: AkSpacing.s1),
            Text(_label, style: TextStyle(color: c.fg, fontSize: 12)),
          ],
        ),
      );
    }
    return AkButton(
      key: const Key('mcp-editor-toolbar-chip'),
      label: _label,
      icon: Icons.hub_outlined,
      onPressed: onPressed,
      variant: AkButtonVariant.outline,
      size: AkControlSize.sm,
      tooltip: '查看 MCP 作品授权',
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
  McpAuthorizeProjectCallback? onAuthorizeProject,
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
  final McpAuthorizeProjectCallback? onAuthorizeProject;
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

  bool get _writable => _config.isProjectWritable(_projectId);

  void _setGrant(bool canWrite) {
    setState(() {
      _config = _config.withProjectGrant(_projectId, canWrite: canWrite);
    });
    widget.onAuthorizeProject?.call(_projectId, canWrite: canWrite);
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
            subtitle: const Text('开启后默认授予可写权限，可随时切换为只读。'),
            trailing: AkSwitch(
              key: const Key('mcp-auth-dialog-toggle'),
              value: _authorized,
              semanticLabel: '授权当前作品',
              onChanged: (value) {
                if (value) {
                  _setGrant(true);
                } else {
                  _revoke();
                }
              },
            ),
          ),
          if (_authorized) ...[
            const SizedBox(height: AkSpacing.s2),
            Row(
              children: [
                Text(
                  '权限',
                  style: TextStyle(color: c.fgSecondary, fontSize: 12),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('mcp-auth-dialog-writable'),
                  label: '可写（默认）',
                  variant: _writable
                      ? AkButtonVariant.primary
                      : AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  selected: _writable,
                  onPressed: () => _setGrant(true),
                ),
                const SizedBox(width: AkSpacing.s1),
                AkButton(
                  key: const Key('mcp-auth-dialog-readonly'),
                  label: '只读',
                  variant: !_writable
                      ? AkButtonVariant.primary
                      : AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  selected: !_writable,
                  onPressed: () => _setGrant(false),
                ),
              ],
            ),
          ],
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
                          sessions[i].canWrite ? '可写' : '只读',
                          tone: sessions[i].canWrite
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
/// 当外部会话持有当前作品写许可或正在编辑时展示。
class McpActiveCollaborationBanner extends StatelessWidget {
  const McpActiveCollaborationBanner({
    super.key,
    required this.clientName,
    required this.writeCount,
    this.canWrite = true,
    this.onStopAndTakeOver,
  });

  final String clientName;
  final int writeCount;
  final bool canWrite;
  final VoidCallback? onStopAndTakeOver;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final action = canWrite ? '外部编辑中' : '外部只读协作中';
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
              '$clientName $action，已提交 $writeCount 步',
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

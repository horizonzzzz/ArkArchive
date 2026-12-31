import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:material_ui/material_ui.dart';

/// 桌面 MCP 服务运行状态。
enum McpServerRuntimeState { stopped, starting, running, error }

/// 作品授权管理列表中的单条展示数据。
class McpProjectEntryView {
  const McpProjectEntryView({
    required this.projectId,
    required this.title,
    this.isOpenInEditor = false,
    this.isAuthorized = false,
    this.hasActiveWriterSession = false,
  });

  final String projectId;
  final String title;
  final bool isOpenInEditor;
  final bool isAuthorized;
  final bool hasActiveWriterSession;
}

/// 当前持有作品绑定的外部客户端会话。
class McpActiveSessionView {
  const McpActiveSessionView({
    required this.sessionId,
    required this.clientName,
    required this.boundProjectId,
    required this.boundProjectTitle,
    this.canWrite = true,
    this.writeCount = 0,
    this.isEditing = false,
    this.editReason = '',
  });

  final String sessionId;
  final String clientName;
  final String boundProjectId;
  final String boundProjectTitle;
  final bool canWrite;
  final int writeCount;

  /// 是否正处于活跃编辑回合中；空闲连接时为 `false`。
  final bool isEditing;

  /// 外部客户端本回合的编辑意图摘要，可为空。
  final String editReason;
}

/// 设置页中的桌面 MCP 管理面板。
///
/// 只负责展示与转发操作，不直接读写配置，便于 Wave 2 接线与测试。
class McpSettingsPanel extends StatefulWidget {
  const McpSettingsPanel({
    super.key,
    required this.config,
    this.runtimeState = McpServerRuntimeState.stopped,
    this.endpointUrl,
    this.runtimeError,
    this.clientConfigJson,
    this.projects = const [],
    this.activeSessions = const [],
    this.onEnabledChanged,
    this.onPortChanged,
    this.onCopyConfig,
    this.onCopyEndpoint,
    this.onAuthorizeProject,
    this.onRevokeProject,
    this.onAddImportDir,
    this.onRemoveImportDir,
    this.onStopAndTakeOverSession,
    this.onRevokeSession,
  });

  final AiMcpConfig config;
  final McpServerRuntimeState runtimeState;
  final String? endpointUrl;
  final String? runtimeError;
  final String? clientConfigJson;
  final List<McpProjectEntryView> projects;
  final List<McpActiveSessionView> activeSessions;
  final ValueChanged<bool>? onEnabledChanged;
  final ValueChanged<int>? onPortChanged;
  final VoidCallback? onCopyConfig;
  final VoidCallback? onCopyEndpoint;
  final ValueChanged<String>? onAuthorizeProject;
  final ValueChanged<String>? onRevokeProject;
  final VoidCallback? onAddImportDir;
  final ValueChanged<String>? onRemoveImportDir;
  final ValueChanged<String>? onStopAndTakeOverSession;
  final ValueChanged<String>? onRevokeSession;

  @override
  State<McpSettingsPanel> createState() => _McpSettingsPanelState();
}

class _McpSettingsPanelState extends State<McpSettingsPanel> {
  late final TextEditingController _portCtrl;
  bool _advancedExpanded = false;
  String? _portError;

  @override
  void initState() {
    super.initState();
    _portCtrl = TextEditingController(text: '${widget.config.port}');
  }

  @override
  void didUpdateWidget(covariant McpSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.config.port != widget.config.port) {
      final next = '${widget.config.port}';
      if (_portCtrl.text != next) _portCtrl.text = next;
      _portError = null;
    }
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    super.dispose();
  }

  void _applyPort() {
    final parsed = int.tryParse(_portCtrl.text.trim());
    if (parsed == null || !AiMcpConfig.isValidPort(parsed)) {
      setState(() => _portError = '端口需为 1024-65535，或填 0 自动选择');
      return;
    }
    setState(() => _portError = null);
    widget.onPortChanged?.call(parsed);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildServiceSection(c),
        const SizedBox(height: AkSpacing.s4),
        _buildProjectsSection(c),
        const SizedBox(height: AkSpacing.s4),
        _buildImportDirsSection(c),
        const SizedBox(height: AkSpacing.s4),
        _buildSessionsSection(c),
      ],
    );
  }

  Widget _labelWithHelp(
    AkSemantic c,
    String title, {
    String? help,
    Key? helpKey,
    double fontSize = AkTypography.md,
    FontWeight fontWeight = FontWeight.w500,
    Color? color,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          title,
          style: TextStyle(
            color: color ?? c.fg,
            fontSize: fontSize,
            fontWeight: fontWeight,
          ),
        ),
      ),
      if (help != null && help.isNotEmpty) ...[
        const SizedBox(width: 4),
        AkHelpTip(key: helpKey, title: title, message: help),
      ],
    ],
  );

  Widget _panelHeader(
    AkSemantic c,
    String title,
    String help, {
    Key? helpKey,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: AkSpacing.s3),
    child: _labelWithHelp(
      c,
      title,
      help: help,
      helpKey: helpKey,
      fontSize: AkTypography.body,
      fontWeight: FontWeight.w600,
    ),
  );

  Widget _buildServiceSection(AkSemantic c) {
    final (label, tone) = switch (widget.runtimeState) {
      McpServerRuntimeState.stopped => ('未启用', AkTagTone.subtle),
      McpServerRuntimeState.starting => ('启动中', AkTagTone.warningSoft),
      McpServerRuntimeState.running => ('运行中', AkTagTone.successSoft),
      McpServerRuntimeState.error => ('异常', AkTagTone.dangerSoft),
    };
    final endpoint = widget.endpointUrl?.trim() ?? '';
    final configJson = widget.clientConfigJson?.trim() ?? '';
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            c,
            '桌面 MCP 服务',
            '允许外部 AI 客户端通过本机 Streamable HTTP 访问当前作品。',
            helpKey: const Key('mcp-service-help'),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AkSpacing.s1),
            child: Row(
              children: [
                Expanded(
                  child: _labelWithHelp(
                    c,
                    '启用桌面 MCP 服务',
                    help: '仅在应用运行期间监听本机回环地址。',
                    helpKey: const Key('mcp-enabled-help'),
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkSwitch(
                  key: const Key('mcp-enabled-switch'),
                  value: widget.config.enabled,
                  onChanged: widget.onEnabledChanged,
                  semanticLabel: '启用桌面 MCP 服务',
                ),
              ],
            ),
          ),
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              Text(
                '服务状态',
                style: TextStyle(
                  color: c.fgSecondary,
                  fontSize: AkTypography.sm,
                ),
              ),
              const SizedBox(width: AkSpacing.s2),
              AkTag(label, tone: tone),
              if (widget.runtimeState == McpServerRuntimeState.starting) ...[
                const SizedBox(width: AkSpacing.s2),
                AkPulseDot(color: c.warning, active: true),
              ],
            ],
          ),
          if (widget.runtimeError != null &&
              widget.runtimeError!.trim().isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: widget.runtimeError!.trim(),
              tone: AkNoticeTone.danger,
            ),
          ],
          if (widget.config.enabled) ...[
            const SizedBox(height: AkSpacing.s3),
            Text(
              '本机地址',
              style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
            ),
            const SizedBox(height: AkSpacing.s1),
            Row(
              children: [
                Expanded(
                  child: Text(
                    endpoint.isEmpty ? '尚未启动' : endpoint,
                    style: AkTypography.tacticalCode.copyWith(
                      color: c.fg,
                      fontSize: AkTypography.xs,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('mcp-copy-endpoint'),
                  label: '复制地址',
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: endpoint.isEmpty ? null : widget.onCopyEndpoint,
                ),
              ],
            ),
            const SizedBox(height: AkSpacing.s3),
            _labelWithHelp(
              c,
              '客户端配置',
              help: '适用于支持 Streamable HTTP 的外部 AI 客户端。',
              helpKey: const Key('mcp-client-config-help'),
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w400,
              color: c.fgSecondary,
            ),
            const SizedBox(height: AkSpacing.s1),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(AkSpacing.s2),
              decoration: BoxDecoration(
                color: c.bgInset,
                border: Border.all(color: c.borderSubtle),
              ),
              child: SelectableText(
                configJson.isEmpty ? '// 开启服务后生成客户端配置' : configJson,
                style: AkTypography.tacticalCode.copyWith(
                  color: c.fgSecondary,
                  fontSize: AkTypography.xs,
                  fontWeight: FontWeight.w400,
                  height: 1.5,
                ),
              ),
            ),
            const SizedBox(height: AkSpacing.s2),
            Align(
              alignment: Alignment.centerLeft,
              child: AkButton(
                key: const Key('mcp-copy-client-config'),
                label: '复制客户端配置',
                icon: Icons.copy_all_outlined,
                variant: AkButtonVariant.outline,
                size: AkControlSize.sm,
                onPressed: widget.onCopyConfig,
              ),
            ),
          ],
          const SizedBox(height: AkSpacing.s3),
          const AkDivider(),
          const SizedBox(height: AkSpacing.s2),
          Align(
            alignment: Alignment.centerLeft,
            child: AkButton(
              key: const Key('mcp-advanced-toggle'),
              label: '高级设置（端口 ${widget.config.port}）',
              trailingIcon: _advancedExpanded
                  ? Icons.expand_less
                  : Icons.expand_more,
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () =>
                  setState(() => _advancedExpanded = !_advancedExpanded),
            ),
          ),
          if (_advancedExpanded) ...[
            const SizedBox(height: AkSpacing.s2),
            _labelWithHelp(
              c,
              '监听端口',
              help: '端口需为 1024-65535，或填 0 自动选择。',
              helpKey: const Key('mcp-port-help'),
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w400,
              color: c.fgSecondary,
            ),
            const SizedBox(height: AkSpacing.s1),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: AkInput(
                    key: const Key('mcp-port-input'),
                    controller: _portCtrl,
                    hintText: '38471',
                    errorText: _portError,
                    keyboardType: TextInputType.number,
                    onSubmitted: (_) => _applyPort(),
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('mcp-port-save'),
                  label: '保存端口',
                  variant: AkButtonVariant.outline,
                  onPressed: _applyPort,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildProjectsSection(AkSemantic c) {
    final projects = widget.projects;
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            c,
            '作品授权管理',
            '开启后外部 MCP 客户端可读取此作品，并在开启编辑回合后修改内容。',
            helpKey: const Key('mcp-projects-help'),
          ),
          if (projects.isEmpty)
            const AkEmpty(
              icon: Icons.folder_open_outlined,
              title: '暂无本地作品',
              message: '创建作品后可在此授权外部 MCP 客户端访问。',
            )
          else
            for (var i = 0; i < projects.length; i++) ...[
              if (i > 0) const AkDivider(),
              _buildProjectRow(c, projects[i]),
            ],
        ],
      ),
    );
  }

  Widget _buildProjectRow(AkSemantic c, McpProjectEntryView project) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AkSpacing.s2),
      child: Row(
        children: [
          Expanded(
            child: Wrap(
              spacing: AkSpacing.s2,
              runSpacing: AkSpacing.s1,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  project.title,
                  style: TextStyle(
                    color: c.fg,
                    fontSize: AkTypography.md,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (project.isOpenInEditor)
                  const AkTag('当前打开', tone: AkTagTone.accentSoft),
                if (project.hasActiveWriterSession) ...[
                  AkPulseDot(color: c.warning, active: true),
                  const AkTag('外部编辑中', tone: AkTagTone.warningSoft),
                ],
              ],
            ),
          ),
          const SizedBox(width: AkSpacing.s2),
          AkSwitch(
            key: Key('mcp-project-auth-${project.projectId}'),
            value: project.isAuthorized,
            semanticLabel: '授权 ${project.title}',
            onChanged: (value) {
              if (value) {
                widget.onAuthorizeProject?.call(project.projectId);
              } else {
                widget.onRevokeProject?.call(project.projectId);
              }
            },
          ),
        ],
      ),
    );
  }

  Widget _buildImportDirsSection(AkSemantic c) {
    final dirs = widget.config.allowedImportDirs;
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            c,
            '本地素材导入目录白名单',
            '外部客户端只能从下列目录导入图片或音频素材。',
            helpKey: const Key('mcp-import-dirs-help'),
          ),
          if (dirs.isEmpty)
            Text(
              '尚未授权任何本地素材目录。',
              style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
            )
          else
            for (var i = 0; i < dirs.length; i++) ...[
              if (i > 0) const AkDivider(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AkSpacing.s1),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        dirs[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.fg,
                          fontSize: AkTypography.sm,
                        ),
                      ),
                    ),
                    const SizedBox(width: AkSpacing.s2),
                    AkButton(
                      key: Key('mcp-remove-import-dir-$i'),
                      label: '移除',
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.sm,
                      onPressed: () => widget.onRemoveImportDir?.call(dirs[i]),
                    ),
                  ],
                ),
              ),
            ],
          const SizedBox(height: AkSpacing.s2),
          Align(
            alignment: Alignment.centerLeft,
            child: AkButton(
              key: const Key('mcp-add-import-dir'),
              label: '添加目录',
              icon: Icons.add,
              variant: AkButtonVariant.outline,
              size: AkControlSize.sm,
              onPressed: widget.onAddImportDir,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSessionsSection(AkSemantic c) {
    final sessions = widget.activeSessions;
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            c,
            '活跃外部会话',
            '当前已连接的外部客户端会话；仅在开启编辑回合后显示为编辑中。停止并接管仅打断当次编辑，不取消作品授权；如需彻底切断请点断开。',
            helpKey: const Key('mcp-sessions-help'),
          ),
          if (sessions.isEmpty)
            Text(
              '当前没有外部客户端会话。',
              style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
            )
          else
            for (var i = 0; i < sessions.length; i++) ...[
              if (i > 0) const AkDivider(),
              _buildSessionRow(c, sessions[i]),
            ],
        ],
      ),
    );
  }

  Widget _buildSessionRow(AkSemantic c, McpActiveSessionView session) {
    return Padding(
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
                session.clientName,
                style: TextStyle(
                  color: c.fg,
                  fontSize: AkTypography.md,
                  fontWeight: FontWeight.w600,
                ),
              ),
              AkTag(
                session.isEditing ? '编辑中' : '已连接',
                tone: session.isEditing
                    ? AkTagTone.warningSoft
                    : AkTagTone.subtle,
              ),
              AkTag(
                '已写 ${session.writeCount} 次',
                tone: AkTagTone.outline,
                tactical: true,
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          Text(
            '绑定作品：${session.boundProjectTitle}',
            style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
          ),
          if (session.isEditing && session.editReason.trim().isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s1),
            Text(
              '编辑说明：${session.editReason.trim()}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: AkTypography.sm,
              ),
            ),
          ],
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              if (session.isEditing) ...[
                AkButton(
                  key: Key('mcp-session-takeover-${session.sessionId}'),
                  label: '停止并接管',
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: () => widget.onStopAndTakeOverSession?.call(
                    session.sessionId,
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
              ],
              AkButton(
                key: Key('mcp-session-revoke-${session.sessionId}'),
                label: '断开',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () =>
                    widget.onRevokeSession?.call(session.sessionId),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

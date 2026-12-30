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
    this.canWrite = true,
    this.hasActiveWriterSession = false,
  });

  final String projectId;
  final String title;
  final bool isOpenInEditor;
  final bool isAuthorized;
  final bool canWrite;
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
  });

  final String sessionId;
  final String clientName;
  final String boundProjectId;
  final String boundProjectTitle;
  final bool canWrite;
  final int writeCount;
}

/// 授权作品回调；新建授权默认直接可写。
typedef McpAuthorizeProjectCallback = void Function(
  String projectId, {
  required bool canWrite,
});

/// 设置页中的桌面 MCP 管理面板。
///
/// 只负责展示与转发操作，不直接读写配置或密钥，便于 Wave 2 接线与测试。
class McpSettingsPanel extends StatefulWidget {
  const McpSettingsPanel({
    super.key,
    required this.config,
    this.runtimeState = McpServerRuntimeState.stopped,
    this.endpointUrl,
    this.runtimeError,
    this.bearerToken,
    this.clientConfigJson,
    this.projects = const [],
    this.activeSessions = const [],
    this.onEnabledChanged,
    this.onPortChanged,
    this.onFollowFocusChanged,
    this.onAllowImageReturnChanged,
    this.onCopyConfig,
    this.onCopyEndpoint,
    this.onCopyToken,
    this.onRotateToken,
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
  final String? bearerToken;
  final String? clientConfigJson;
  final List<McpProjectEntryView> projects;
  final List<McpActiveSessionView> activeSessions;
  final ValueChanged<bool>? onEnabledChanged;
  final ValueChanged<int>? onPortChanged;
  final ValueChanged<bool>? onFollowFocusChanged;
  final ValueChanged<bool>? onAllowImageReturnChanged;
  final VoidCallback? onCopyConfig;
  final VoidCallback? onCopyEndpoint;
  final VoidCallback? onCopyToken;
  final VoidCallback? onRotateToken;
  final McpAuthorizeProjectCallback? onAuthorizeProject;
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
  bool _tokenVisible = false;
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
    if (oldWidget.bearerToken != widget.bearerToken) {
      _tokenVisible = false;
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
        _buildStatusSection(c),
        if (widget.config.enabled) ...[
          const SizedBox(height: AkSpacing.s4),
          _buildConnectionSection(c),
        ],
        const SizedBox(height: AkSpacing.s4),
        _buildProjectsSection(c),
        const SizedBox(height: AkSpacing.s4),
        _buildImportDirsSection(c),
        const SizedBox(height: AkSpacing.s4),
        _buildBehaviorAndSessionsSection(c),
      ],
    );
  }

  Widget _panelHeader(AkSemantic c, String title, String subtitle) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        title,
        style: TextStyle(
          color: c.fg,
          fontSize: AkTypography.body,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: AkSpacing.s1),
      Text(
        subtitle,
        style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
      ),
      const SizedBox(height: AkSpacing.s3),
    ],
  );

  Widget _buildStatusSection(AkSemantic c) {
    final (label, tone) = switch (widget.runtimeState) {
      McpServerRuntimeState.stopped => ('未启用', AkTagTone.subtle),
      McpServerRuntimeState.starting => ('启动中', AkTagTone.warningSoft),
      McpServerRuntimeState.running => ('运行中', AkTagTone.successSoft),
      McpServerRuntimeState.error => ('异常', AkTagTone.dangerSoft),
    };
    final endpoint = widget.endpointUrl?.trim() ?? '';
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(
            c,
            '桌面 MCP 服务',
            '允许外部 AI 客户端通过本机 Streamable HTTP 访问当前作品。',
          ),
          AkListItem(
            title: const Text('启用桌面 MCP 服务'),
            subtitle: const Text('仅在应用运行期间监听本机回环地址。'),
            trailing: AkSwitch(
              key: const Key('mcp-enabled-switch'),
              value: widget.config.enabled,
              onChanged: widget.onEnabledChanged,
              semanticLabel: '启用桌面 MCP 服务',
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
          Text(
            '监听端口',
            style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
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
      ),
    );
  }

  Widget _buildConnectionSection(AkSemantic c) {
    final token = widget.bearerToken?.trim() ?? '';
    final hasToken = token.isNotEmpty;
    final masked = hasToken
        ? (_tokenVisible ? token : '•' * token.length.clamp(8, 24))
        : '尚未生成令牌';
    final configJson = widget.clientConfigJson?.trim() ?? '';
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(c, '连接配置与令牌', '外部客户端需携带 Bearer Token 才能调用本机 MCP 服务。'),
          Text(
            'Bearer Token',
            style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
          ),
          const SizedBox(height: AkSpacing.s1),
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AkSpacing.s2,
              vertical: AkSpacing.s2,
            ),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border.all(color: c.borderSubtle),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    masked,
                    key: const Key('mcp-token-display'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AkTypography.tacticalCode.copyWith(
                      color: c.fg,
                      fontSize: AkTypography.xs,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('mcp-token-toggle'),
                  label: _tokenVisible ? '隐藏' : '显示',
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: hasToken
                      ? () => setState(() => _tokenVisible = !_tokenVisible)
                      : null,
                ),
                const SizedBox(width: AkSpacing.s1),
                AkButton(
                  key: const Key('mcp-token-copy'),
                  label: '复制',
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: hasToken ? widget.onCopyToken : null,
                ),
                const SizedBox(width: AkSpacing.s1),
                AkButton(
                  key: const Key('mcp-token-rotate'),
                  label: '重置令牌',
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: widget.onRotateToken,
                ),
              ],
            ),
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            '客户端配置（Streamable HTTP）',
            style: TextStyle(color: c.fgSecondary, fontSize: AkTypography.sm),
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
          _panelHeader(c, '作品授权管理', '仅被授权的作品允许外部客户端读取；可写权限允许客户端提交剧情修改。'),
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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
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
                    widget.onAuthorizeProject?.call(
                      project.projectId,
                      canWrite: true,
                    );
                  } else {
                    widget.onRevokeProject?.call(project.projectId);
                  }
                },
              ),
            ],
          ),
          if (project.isAuthorized) ...[
            const SizedBox(height: AkSpacing.s1),
            Row(
              children: [
                Text(
                  '权限',
                  style: TextStyle(
                    color: c.fgSecondary,
                    fontSize: AkTypography.sm,
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: Key('mcp-project-writable-${project.projectId}'),
                  label: '可写',
                  variant: project.canWrite
                      ? AkButtonVariant.primary
                      : AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  selected: project.canWrite,
                  onPressed: () => widget.onAuthorizeProject?.call(
                    project.projectId,
                    canWrite: true,
                  ),
                ),
                const SizedBox(width: AkSpacing.s1),
                AkButton(
                  key: Key('mcp-project-readonly-${project.projectId}'),
                  label: '只读',
                  variant: !project.canWrite
                      ? AkButtonVariant.primary
                      : AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  selected: !project.canWrite,
                  onPressed: () => widget.onAuthorizeProject?.call(
                    project.projectId,
                    canWrite: false,
                  ),
                ),
              ],
            ),
          ],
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
          _panelHeader(c, '本地素材导入目录白名单', '外部客户端只能从下列目录导入图片或音频素材。'),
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

  Widget _buildBehaviorAndSessionsSection(AkSemantic c) {
    final sessions = widget.activeSessions;
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _panelHeader(c, '协作行为与活跃会话', '控制外部客户端可读取的内容，以及当前占用作品的客户端会话。'),
          AkListItem(
            title: const Text('允许返回试播画面与素材拼图'),
            subtitle: const Text('关闭后仅返回文本与资源路径，不附带图片内容。'),
            trailing: AkSwitch(
              key: const Key('mcp-allow-image-return-switch'),
              value: widget.config.allowImageReturn,
              semanticLabel: '允许返回试播画面与素材拼图',
              onChanged: widget.onAllowImageReturnChanged,
            ),
          ),
          const SizedBox(height: AkSpacing.s1),
          AkListItem(
            title: const Text('编辑器跟随高亮定位'),
            subtitle: const Text('外部客户端定位节点时，编辑器自动滚动并高亮对应步骤。'),
            trailing: AkSwitch(
              key: const Key('mcp-follow-focus-switch'),
              value: widget.config.followFocus,
              semanticLabel: '编辑器跟随高亮定位',
              onChanged: widget.onFollowFocusChanged,
            ),
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            '活跃外部会话',
            style: TextStyle(
              color: c.fgSecondary,
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AkSpacing.s1),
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
                session.canWrite ? '可写' : '只读',
                tone: session.canWrite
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
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              AkButton(
                key: Key('mcp-session-takeover-${session.sessionId}'),
                label: '停止并接管',
                variant: AkButtonVariant.outline,
                size: AkControlSize.sm,
                onPressed: () =>
                    widget.onStopAndTakeOverSession?.call(session.sessionId),
              ),
              const SizedBox(width: AkSpacing.s2),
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

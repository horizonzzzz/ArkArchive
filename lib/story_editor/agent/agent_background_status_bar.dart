import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';

import 'package:material_ui/material_ui.dart';

/// 后台内置对话 Agent 任务的运行状态。
enum AgentBackgroundBarState { running, awaitingConfirm, completed, failed }

/// 状态条中单个后台任务的展示数据。
@immutable
class AgentBackgroundBarItem {
  const AgentBackgroundBarItem({
    required this.projectId,
    required this.projectTitle,
    required this.state,
    required this.statusLabel,
    this.conversationTitle = '',
  });

  final String projectId;
  final String projectTitle;
  final AgentBackgroundBarState state;
  final String statusLabel;
  final String conversationTitle;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AgentBackgroundBarItem &&
          projectId == other.projectId &&
          projectTitle == other.projectTitle &&
          state == other.state &&
          statusLabel == other.statusLabel &&
          conversationTitle == other.conversationTitle;

  @override
  int get hashCode => Object.hash(
    projectId,
    projectTitle,
    state,
    statusLabel,
    conversationTitle,
  );
}

/// 后台 Agent 任务常驻底部的轻量状态条，支持一键返回对应作品。
class AgentBackgroundStatusBar extends StatefulWidget {
  const AgentBackgroundStatusBar({
    super.key,
    required this.items,
    required this.onReturnToProject,
    required this.onStopProject,
    required this.onDismissItem,
    this.bottomSafeArea = false,
  });

  /// 已按优先级排序的任务列表，首项为主任务。
  final List<AgentBackgroundBarItem> items;
  final void Function(String projectId) onReturnToProject;
  final void Function(String projectId) onStopProject;
  final void Function(String projectId) onDismissItem;
  final bool bottomSafeArea;

  @override
  State<AgentBackgroundStatusBar> createState() =>
      _AgentBackgroundStatusBarState();
}

class _AgentBackgroundStatusBarState extends State<AgentBackgroundStatusBar> {
  bool _expanded = false;

  @override
  void didUpdateWidget(covariant AgentBackgroundStatusBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.items.length <= 1) _expanded = false;
  }

  Color _stateColor(AkSemantic c, AgentBackgroundBarState state) =>
      switch (state) {
        AgentBackgroundBarState.running => c.accent,
        AgentBackgroundBarState.awaitingConfirm => c.warning,
        AgentBackgroundBarState.completed => c.success,
        AgentBackgroundBarState.failed => c.danger,
      };

  Widget _stateIcon(AkSemantic c, AgentBackgroundBarState state) =>
      switch (state) {
        AgentBackgroundBarState.running => const AkSpinner(size: 14),
        AgentBackgroundBarState.awaitingConfirm => SizedBox(
          width: 16,
          child: Center(child: AkPulseDot(color: c.warning, size: 8)),
        ),
        AgentBackgroundBarState.completed => Icon(
          Icons.check_circle_outline,
          size: 16,
          color: c.success,
        ),
        AgentBackgroundBarState.failed => Icon(
          Icons.error_outline,
          size: 16,
          color: c.danger,
        ),
      };

  String _titleOf(AgentBackgroundBarItem item) {
    final title = item.projectTitle.isEmpty ? '未命名作品' : item.projectTitle;
    return '《$title》';
  }

  String _subtitleOf(AgentBackgroundBarItem item) {
    if (item.conversationTitle.isEmpty) return item.statusLabel;
    return '${item.statusLabel} · ${item.conversationTitle}';
  }

  bool _isActive(AgentBackgroundBarState state) =>
      state == AgentBackgroundBarState.running ||
      state == AgentBackgroundBarState.awaitingConfirm;

  Widget _returnButton(AgentBackgroundBarItem item) => AkButton(
    key: Key('agent-bg-return-${item.projectId}'),
    variant: item.state == AgentBackgroundBarState.awaitingConfirm
        ? AkButtonVariant.primary
        : AkButtonVariant.standard,
    size: AkControlSize.xs,
    onPressed: () => widget.onReturnToProject(item.projectId),
    label: item.state == AgentBackgroundBarState.awaitingConfirm ? '去确认' : '返回',
  );

  Widget _trailingAction(AgentBackgroundBarItem item) => _isActive(item.state)
      ? AkButton(
          key: Key('agent-bg-stop-${item.projectId}'),
          variant: AkButtonVariant.ghost,
          size: AkControlSize.xs,
          onPressed: () => widget.onStopProject(item.projectId),
          label: '停止',
        )
      : AkIconButton(
          key: Key('agent-bg-dismiss-${item.projectId}'),
          size: AkControlSize.xs,
          tooltip: '关闭提示',
          onPressed: () => widget.onDismissItem(item.projectId),
          icon: Icons.close,
        );

  Widget _buildExpandedItem(AgentBackgroundBarItem item, AkSemantic c) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onReturnToProject(item.projectId),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.borderSubtle)),
        ),
        child: Row(
          children: [
            _stateIcon(c, item.state),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _titleOf(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      fontWeight: FontWeight.w600,
                      color: c.fg,
                    ),
                  ),
                  Text(
                    _subtitleOf(item),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _returnButton(item),
            const SizedBox(width: 4),
            _trailingAction(item),
          ],
        ),
      ),
    );
  }

  Widget _buildPrimaryRow(AgentBackgroundBarItem primary, AkSemantic c) {
    final color = _stateColor(c, primary.state);
    final multi = widget.items.length > 1;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => widget.onReturnToProject(primary.projectId),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            _stateIcon(c, primary.state),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          _titleOf(primary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            fontWeight: FontWeight.w600,
                            color: c.fg,
                          ),
                        ),
                      ),
                      if (multi) ...[
                        const SizedBox(width: 6),
                        AkTag(
                          '共 ${widget.items.length} 项',
                          tone: AkTagTone.subtle,
                        ),
                      ],
                    ],
                  ),
                  Text(
                    _subtitleOf(primary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: AkTypography.xs,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            _returnButton(primary),
            const SizedBox(width: 4),
            _trailingAction(primary),
            if (multi) ...[
              const SizedBox(width: 4),
              AkIconButton(
                key: const Key('agent-bg-toggle-expand'),
                size: AkControlSize.xs,
                tooltip: _expanded ? '收起任务列表' : '展开任务列表',
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: _expanded
                    ? Icons.keyboard_arrow_down
                    : Icons.keyboard_arrow_up,
                color: color,
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final c = AkControlTheme.colorsOf(context);
    final primary = widget.items.first;
    final statusColor = _stateColor(c, primary.state);
    final rest = widget.items.skip(1).toList(growable: false);
    final showList = _expanded && rest.isNotEmpty;

    Widget bar = Container(
      key: const Key('agent-background-status-bar'),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(
          top: BorderSide(color: c.borderStrong),
          left: BorderSide(color: statusColor, width: AkSpacing.barW),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showList)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: rest.length,
                itemBuilder: (context, index) =>
                    _buildExpandedItem(rest[index], c),
              ),
            ),
          _buildPrimaryRow(primary, c),
        ],
      ),
    );
    if (widget.bottomSafeArea) {
      bar = SafeArea(top: false, left: false, right: false, child: bar);
    }
    return bar;
  }
}

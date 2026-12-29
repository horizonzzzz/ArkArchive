import 'dart:async';
import 'dart:math' as math;

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// 历史对话列表条目的展示模型。
class AgentConversationHistoryItem {
  const AgentConversationHistoryItem({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.turnCount,
    required this.messageCount,
    this.previewText = '',
    this.hasCompressedHistory = false,
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final int turnCount;
  final int messageCount;
  final String previewText;
  final bool hasCompressedHistory;
}

/// 历史对话弹窗的完整展示状态。
class AgentConversationHistoryViewState {
  const AgentConversationHistoryViewState({
    this.items = const [],
    this.activeConversationId,
    this.maxConversations = 50,
    this.isBusy = false,
  });

  final List<AgentConversationHistoryItem> items;
  final String? activeConversationId;
  final int maxConversations;

  /// 切换、删除或清空进行中时为 `true`，用于禁用重复操作。
  final bool isBusy;
}

/// 弹出「历史对话」弹窗。
///
/// 弹窗只负责展示与触发回调，数据读写由调用方通过 [stateListenable] 与回调驱动。
Future<void> showAgentConversationHistoryDialog({
  required BuildContext context,
  required ValueListenable<AgentConversationHistoryViewState> stateListenable,
  required Future<bool> Function() onStartNew,
  required Future<bool> Function(String conversationId) onSelect,
  required Future<void> Function(String conversationId, String newTitle)
  onRename,
  required Future<void> Function(String conversationId) onDelete,
  required Future<void> Function() onClearAll,
  DateTime Function()? nowProvider,
}) {
  final colors = AkControlTheme.colorsOf(context);
  final defaultSize = AkControlTheme.defaultSizeOf(context);
  return showAkDialog<void>(
    context: context,
    builder: (_) => AkControlTheme(
      colors: colors,
      defaultSize: defaultSize,
      child: AgentConversationHistoryDialog(
        stateListenable: stateListenable,
        onStartNew: onStartNew,
        onSelect: onSelect,
        onRename: onRename,
        onDelete: onDelete,
        onClearAll: onClearAll,
        nowProvider: nowProvider,
      ),
    ),
  );
}

/// 剧情助手历史对话独立弹窗。
class AgentConversationHistoryDialog extends StatefulWidget {
  const AgentConversationHistoryDialog({
    super.key,
    required this.stateListenable,
    required this.onStartNew,
    required this.onSelect,
    required this.onRename,
    required this.onDelete,
    required this.onClearAll,
    this.nowProvider,
  });

  final ValueListenable<AgentConversationHistoryViewState> stateListenable;
  final Future<bool> Function() onStartNew;
  final Future<bool> Function(String conversationId) onSelect;
  final Future<void> Function(String conversationId, String newTitle) onRename;
  final Future<void> Function(String conversationId) onDelete;
  final Future<void> Function() onClearAll;
  final DateTime Function()? nowProvider;

  @override
  State<AgentConversationHistoryDialog> createState() =>
      _AgentConversationHistoryDialogState();
}

class _AgentConversationHistoryDialogState
    extends State<AgentConversationHistoryDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _busy = false;

  bool get _isBusy => _busy || widget.stateListenable.value.isBusy;

  DateTime get _now => (widget.nowProvider ?? DateTime.now)();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _runBusy(Future<void> Function() action) async {
    if (_isBusy) return;
    setState(() => _busy = true);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handleSelect(String conversationId) async {
    if (_isBusy) return;
    setState(() => _busy = true);
    var close = false;
    try {
      close = await widget.onSelect(conversationId);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (close && mounted) Navigator.of(context).pop();
  }

  Future<void> _handleStartNew() async {
    if (_isBusy) return;
    setState(() => _busy = true);
    var close = false;
    try {
      close = await widget.onStartNew();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (close && mounted) Navigator.of(context).pop();
  }

  List<AkMenuEntry<String>> _menuEntries() => const [
    AkMenuEntry(value: 'rename', label: '重命名', icon: Icons.edit_outlined),
    AkMenuEntry(
      value: 'delete',
      label: '删除对话',
      icon: Icons.delete_outline,
      danger: true,
    ),
  ];

  Future<void> _handleMenuAction(
    AgentConversationHistoryItem item,
    String action,
  ) async {
    if (_isBusy) return;
    switch (action) {
      case 'rename':
        await _showRenameDialog(item);
      case 'delete':
        await _confirmDelete(item);
    }
  }

  Future<void> _showRenameDialog(AgentConversationHistoryItem item) async {
    final colors = AkControlTheme.colorsOf(context);
    final defaultSize = AkControlTheme.defaultSizeOf(context);
    final newTitle = await showAkDialog<String>(
      context: context,
      builder: (_) => AkControlTheme(
        colors: colors,
        defaultSize: defaultSize,
        child: _RenameConversationDialog(initialTitle: item.title),
      ),
    );
    if (!mounted || newTitle == null) return;
    await _runBusy(() => widget.onRename(item.id, newTitle));
  }

  Future<void> _confirmDelete(AgentConversationHistoryItem item) async {
    final colors = AkControlTheme.colorsOf(context);
    final defaultSize = AkControlTheme.defaultSizeOf(context);
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialogContext) => AkControlTheme(
        colors: colors,
        defaultSize: defaultSize,
        child: AkDialog(
          title: '删除对话',
          size: AkDialogSize.sm,
          accentColor: colors.danger,
          content: Text(
            '将删除「${item.title}」的对话记录，不会撤回已写入作品的修改。',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: colors.fgSecondary,
              height: 1.55,
            ),
          ),
          actions: [
            AkButton(
              key: const Key('agent-history-delete-cancel'),
              label: '取消',
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            AkButton(
              key: const Key('agent-history-delete-confirm'),
              label: '删除',
              variant: AkButtonVariant.danger,
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    await _runBusy(() => widget.onDelete(item.id));
  }

  Future<void> _confirmClearAll(int count) async {
    final colors = AkControlTheme.colorsOf(context);
    final defaultSize = AkControlTheme.defaultSizeOf(context);
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialogContext) => AkControlTheme(
        colors: colors,
        defaultSize: defaultSize,
        child: AkDialog(
          title: '清空全部历史',
          size: AkDialogSize.sm,
          accentColor: colors.danger,
          content: Text(
            '将删除本作品的全部 $count 条历史对话记录，不会撤回已写入作品的修改。',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: colors.fgSecondary,
              height: 1.55,
            ),
          ),
          actions: [
            AkButton(
              key: const Key('agent-history-clear-cancel'),
              label: '取消',
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(false),
            ),
            AkButton(
              key: const Key('agent-history-clear-confirm'),
              label: '清空全部',
              variant: AkButtonVariant.danger,
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    await _runBusy(() => widget.onClearAll());
  }

  String _formatRelativeTime(DateTime time) {
    final now = _now.toLocal();
    final local = time.toLocal();
    final diff = now.difference(local);
    if (diff.isNegative || diff.inMinutes < 1) return '刚刚';
    if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
    final sameDay =
        local.year == now.year &&
        local.month == now.month &&
        local.day == now.day;
    if (diff.inHours < 24 && sameDay) return '${diff.inHours} 小时前';
    final yesterday = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 1));
    if (local.year == yesterday.year &&
        local.month == yesterday.month &&
        local.day == yesterday.day) {
      return '昨天 ${_two(local.hour)}:${_two(local.minute)}';
    }
    if (local.year == now.year) {
      return '${_two(local.month)}-${_two(local.day)} '
          '${_two(local.hour)}:${_two(local.minute)}';
    }
    return '${local.year}-${_two(local.month)}-${_two(local.day)}';
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  Widget _buildItem(
    BuildContext context,
    AgentConversationHistoryViewState state,
    AgentConversationHistoryItem item,
    bool busy,
  ) {
    final c = AkControlTheme.colorsOf(context);
    final isActive = item.id == state.activeConversationId;
    final preview = item.previewText.trim();

    return AkContextMenuRegion<String>(
      itemBuilder: (_, _) => _menuEntries(),
      onSelected: (action) => unawaited(_handleMenuAction(item, action)),
      enableLongPress: true,
      mobileSheetTitle: item.title,
      child: AkListItem(
        key: Key('agent-history-item-${item.id}'),
        selected: isActive,
        showBottomBorder: true,
        onTap: busy ? null : () => unawaited(_handleSelect(item.id)),
        title: Row(
          children: [
            Flexible(
              child: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isActive) ...[
              const SizedBox(width: 6),
              const AkTag('当前', tone: AkTagTone.accent),
            ],
            if (item.hasCompressedHistory) ...[
              const SizedBox(width: 4),
              const AkTag('已压缩', tone: AkTagTone.subtle),
            ],
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${_formatRelativeTime(item.updatedAt)} · ${item.turnCount} 轮',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (preview.isNotEmpty)
              Text(
                preview,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.xs,
                  color: c.fgSubtle,
                  height: 1.35,
                ),
              ),
          ],
        ),
        trailing: AkMenuButton<String>(
          key: Key('agent-history-menu-${item.id}'),
          tooltip: '更多操作',
          size: AkControlSize.sm,
          itemBuilder: (_) => _menuEntries(),
          onSelected: (action) => unawaited(_handleMenuAction(item, action)),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<AgentConversationHistoryViewState>(
      valueListenable: widget.stateListenable,
      builder: (context, state, _) {
        final c = AkControlTheme.colorsOf(context);
        final busy = _busy || state.isBusy;
        final items = state.items;
        final showSearch = items.length >= 5;
        final query = showSearch ? _query.trim().toLowerCase() : '';
        final filtered = query.isEmpty
            ? items
            : items
                  .where(
                    (item) =>
                        item.title.toLowerCase().contains(query) ||
                        item.previewText.toLowerCase().contains(query),
                  )
                  .toList();
        final maxContentHeight = math.min(
          460.0,
          MediaQuery.sizeOf(context).height * 0.62,
        );

        final Widget body;
        if (items.isEmpty) {
          body = const AkEmpty(
            icon: Icons.history,
            title: '还没有历史对话',
            message: '发送消息后会自动留存本作品的对话记录，可随时恢复继续对话。',
          );
        } else if (filtered.isEmpty) {
          body = const AkEmpty(
            icon: Icons.search_off,
            title: '没有匹配的对话',
            message: '尝试更换关键词，或清空搜索条件。',
          );
        } else {
          body = Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: filtered.length,
              itemBuilder: (context, index) =>
                  _buildItem(context, state, filtered[index], busy),
            ),
          );
        }

        return AkDialog(
          title: '历史对话',
          subtitle: '共 ${items.length} 条 · 最多保留 ${state.maxConversations} 条',
          size: AkDialogSize.md,
          content: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxContentHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (showSearch) ...[
                  AkInput(
                    key: const Key('agent-history-search'),
                    controller: _searchCtrl,
                    hintText: '搜索历史对话标题或内容',
                    prefixIcon: Icons.search,
                    compact: true,
                    textInputAction: TextInputAction.search,
                    onChanged: (value) => setState(() => _query = value),
                    suffix: _query.isEmpty
                        ? null
                        : GestureDetector(
                            key: const Key('agent-history-search-clear'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                            child: Tooltip(
                              message: '清空搜索',
                              child: Icon(
                                Icons.close,
                                size: 14,
                                color: c.fgMuted,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: AkSpacing.s2),
                ],
                body,
              ],
            ),
          ),
          actions: [
            if (items.isNotEmpty)
              AkButton(
                key: const Key('agent-history-clear-all'),
                label: '清空全部',
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: busy
                    ? null
                    : () => unawaited(_confirmClearAll(items.length)),
              ),
            AkButton(
              key: const Key('agent-history-new'),
              label: '新建对话',
              icon: Icons.add_comment_outlined,
              variant: AkButtonVariant.standard,
              size: AkControlSize.sm,
              onPressed: busy ? null : () => unawaited(_handleStartNew()),
            ),
            AkButton(
              key: const Key('agent-history-close'),
              label: '关闭',
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      },
    );
  }
}

class _RenameConversationDialog extends StatefulWidget {
  const _RenameConversationDialog({required this.initialTitle});

  final String initialTitle;

  @override
  State<_RenameConversationDialog> createState() =>
      _RenameConversationDialogState();
}

class _RenameConversationDialogState extends State<_RenameConversationDialog> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialTitle,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    final runes = _ctrl.text.runes;
    if (runes.length > 60) {
      final clamped = String.fromCharCodes(runes.take(60));
      _ctrl.value = TextEditingValue(
        text: clamped,
        selection: TextSelection.collapsed(offset: clamped.length),
      );
    }
    setState(() {});
  }

  void _submit() {
    final trimmed = _ctrl.text.trim();
    if (trimmed.isEmpty) return;
    Navigator.of(context).pop(trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _ctrl.text.trim().isNotEmpty;
    return AkDialog(
      title: '重命名对话',
      size: AkDialogSize.sm,
      content: AkInput(
        key: const Key('agent-history-rename-input'),
        controller: _ctrl,
        labelText: '对话标题',
        hintText: '输入对话标题',
        autofocus: true,
        textInputAction: TextInputAction.done,
        onChanged: _onChanged,
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        AkButton(
          key: const Key('agent-history-rename-cancel'),
          label: '取消',
          size: AkControlSize.sm,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('agent-history-rename-confirm'),
          label: '确定',
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          onPressed: canSubmit ? _submit : null,
        ),
      ],
    );
  }
}

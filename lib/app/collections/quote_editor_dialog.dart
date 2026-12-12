import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';

import 'collections_model.dart';

/// 摘录编辑弹窗的提交结果。
class QuoteEditorResult {
  const QuoteEditorResult({
    required this.lines,
    required this.note,
    required this.tags,
  });

  final List<QuoteLine> lines;
  final String note;
  final List<String> tags;
}

/// 打开「收藏 / 编辑台词摘录」弹窗。
///
/// 当提供 [candidateLines]（如播放器历史对白或全文检索上下文）时，用户可勾选
/// 相邻台词组成最多 [QuoteBookmark.maxLinesPerQuote] 句的段落摘录。
Future<QuoteEditorResult?> showQuoteEditorDialog({
  required BuildContext context,
  required String sourceLabel,
  required List<QuoteLine> selectedLines,
  List<QuoteLine>? candidateLines,
  Set<int>? initialSelectedIndices,
  String initialNote = '',
  List<String> initialTags = const [],
  List<String> suggestedTags = const [],
  String doctorName = '博士',
  bool isEditing = false,
  bool hudScope = false,
}) {
  return showAkDialog<QuoteEditorResult>(
    context: context,
    builder: (dialogContext) {
      final dialog = _QuoteEditorDialog(
        sourceLabel: sourceLabel,
        selectedLines: selectedLines,
        candidateLines: candidateLines,
        initialSelectedIndices: initialSelectedIndices,
        initialNote: initialNote,
        initialTags: initialTags,
        suggestedTags: suggestedTags,
        doctorName: doctorName,
        isEditing: isEditing,
      );
      return hudScope ? AkHudScope(child: dialog) : dialog;
    },
  );
}

class _QuoteEditorDialog extends StatefulWidget {
  const _QuoteEditorDialog({
    required this.sourceLabel,
    required this.selectedLines,
    this.candidateLines,
    this.initialSelectedIndices,
    required this.initialNote,
    required this.initialTags,
    required this.suggestedTags,
    required this.doctorName,
    required this.isEditing,
  });

  final String sourceLabel;
  final List<QuoteLine> selectedLines;
  final List<QuoteLine>? candidateLines;
  final Set<int>? initialSelectedIndices;
  final String initialNote;
  final List<String> initialTags;
  final List<String> suggestedTags;
  final String doctorName;
  final bool isEditing;

  @override
  State<_QuoteEditorDialog> createState() => _QuoteEditorDialogState();
}

class _QuoteEditorDialogState extends State<_QuoteEditorDialog> {
  static const _builtinTags = ['名场面', '伏笔', '人物弧光', '世界观', '金句'];

  late final TextEditingController _noteCtrl = TextEditingController(
    text: widget.initialNote,
  );
  final _tagInputCtrl = TextEditingController();
  late final List<String> _tags = [...widget.initialTags];
  late final Set<int> _selectedIndices;
  bool _expandingContext = false;

  bool get _canExpandContext =>
      widget.candidateLines != null && widget.candidateLines!.length > 1;

  @override
  void initState() {
    super.initState();
    if (_canExpandContext) {
      final total = widget.candidateLines!.length;
      final init = widget.initialSelectedIndices;
      _selectedIndices = {
        if (init != null && init.isNotEmpty)
          for (final i in init)
            if (i >= 0 && i < total) i
        else
          total - 1,
      };
    } else {
      _selectedIndices = {};
    }
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    _tagInputCtrl.dispose();
    super.dispose();
  }

  List<QuoteLine> get _currentLines {
    if (!_canExpandContext) return widget.selectedLines;
    final indices = _selectedIndices.toList()..sort();
    return [for (final i in indices) widget.candidateLines![i]];
  }

  void _toggleCandidate(int index) {
    setState(() {
      if (_selectedIndices.contains(index)) {
        if (_selectedIndices.length > 1) {
          _selectedIndices.remove(index);
        }
      } else if (_selectedIndices.length < QuoteBookmark.maxLinesPerQuote) {
        _selectedIndices.add(index);
      }
    });
  }

  void _addTag(String raw) {
    final cleaned = raw.trim();
    if (cleaned.isEmpty || _tags.contains(cleaned) || _tags.length >= 8) {
      _tagInputCtrl.clear();
      return;
    }
    setState(() {
      _tags.add(cleaned);
      _tagInputCtrl.clear();
    });
  }

  void _toggleTag(String tag) {
    setState(() {
      if (_tags.contains(tag)) {
        _tags.remove(tag);
      } else if (_tags.length < 8) {
        _tags.add(tag);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final lines = _currentLines;
    final quickTags = <String>{
      ...widget.suggestedTags,
      ..._builtinTags,
    }.take(8).toList();

    return AkDialog(
      title: widget.isEditing ? '编辑台词摘录' : '收藏到台词摘录本',
      subtitle: widget.sourceLabel,
      size: AkDialogSize.md,
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(
                  '摘录内容（${lines.length} 句）',
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w600,
                    color: c.fgSecondary,
                  ),
                ),
                const Spacer(),
                if (_canExpandContext)
                  AkButton(
                    key: const Key('quote-expand-context-btn'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    icon: _expandingContext
                        ? Icons.unfold_less
                        : Icons.unfold_more,
                    label: _expandingContext ? '收起前后句' : '多选相邻台词',
                    onPressed: () => setState(
                      () => _expandingContext = !_expandingContext,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            if (_expandingContext && _canExpandContext)
              Container(
                constraints: const BoxConstraints(maxHeight: 220),
                decoration: BoxDecoration(
                  color: c.bgInset,
                  border: Border.all(color: c.borderSubtle),
                ),
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.all(6),
                  itemCount: widget.candidateLines!.length,
                  itemBuilder: (context, idx) {
                    final item = widget.candidateLines![idx];
                    final checked = _selectedIndices.contains(idx);
                    final speaker = StoryEngine.replaceNickname(
                      item.speaker,
                      widget.doctorName,
                    );
                    final text = StoryEngine.plainText(
                      StoryEngine.replaceNickname(item.text, widget.doctorName),
                    );
                    return AkListItem.checkboxTile(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 4,
                      ),
                      value: checked,
                      title: speaker.isEmpty ? text : '$speaker：$text',
                      onChanged: (_) => _toggleCandidate(idx),
                    );
                  },
                ),
              )
            else
              Container(
                constraints: const BoxConstraints(maxHeight: 170),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: c.bgSurface2,
                  border: Border(
                    left: BorderSide(color: c.accent, width: 3),
                    top: BorderSide(color: c.borderSubtle),
                    right: BorderSide(color: c.borderSubtle),
                    bottom: BorderSide(color: c.borderSubtle),
                  ),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < lines.length; i++) ...[
                        if (i > 0) const SizedBox(height: 6),
                        if (lines[i].speaker.trim().isNotEmpty)
                          Text(
                            StoryEngine.replaceNickname(
                              lines[i].speaker,
                              widget.doctorName,
                            ),
                            style: TextStyle(
                              fontSize: AkTypography.xs,
                              fontWeight: FontWeight.w700,
                              color: c.accent,
                            ),
                          ),
                        Text(
                          StoryEngine.plainText(
                            StoryEngine.replaceNickname(
                              lines[i].text,
                              widget.doctorName,
                            ),
                          ),
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fg,
                            height: 1.5,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 12),
            Text(
              '个人批注（可选）',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 6),
            AkInput(
              key: const Key('quote-note-input'),
              controller: _noteCtrl,
              hintText: '写下想法、考据笔记或感受…',
              maxLines: 4,
              minLines: 2,
            ),
            const SizedBox(height: 12),
            Text(
              '标签（可选，最多 8 个）',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w600,
                color: c.fgSecondary,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: AkInput(
                    key: const Key('quote-tag-input'),
                    controller: _tagInputCtrl,
                    hintText: '输入自定义标签后回车添加',
                    compact: true,
                    onSubmitted: _addTag,
                  ),
                ),
                const SizedBox(width: 6),
                AkButton(
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  label: '添加',
                  onPressed: () => _addTag(_tagInputCtrl.text),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final tag in {..._tags, ...quickTags})
                  AkChip(
                    label: '# $tag',
                    selected: _tags.contains(tag),
                    onTap: () => _toggleTag(tag),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        AkButton(
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          label: '取消',
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('quote-save-btn'),
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          icon: Icons.bookmark_added_outlined,
          label: widget.isEditing ? '保存修改' : '保存摘录',
          onPressed: lines.isEmpty
              ? null
              : () => Navigator.of(context).pop(
                  QuoteEditorResult(
                    lines: lines,
                    note: _noteCtrl.text.trim(),
                    tags: List.unmodifiable(_tags),
                  ),
                ),
        ),
      ],
    );
  }
}

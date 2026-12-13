import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 剧本台：对白表格与批量改词/替换说话人（P1-6，桌面端优先）。
class EditorScriptView extends StatefulWidget {
  const EditorScriptView({
    super.key,
    required this.project,
    required this.activeScene,
    required this.compact,
    required this.formVersion,
    required this.onEditRow,
    required this.onBatchReplaceSpeaker,
    required this.onJumpToRow,
    required this.onExportScript,
    required this.onAppendDialogue,
    required this.onAppendDialogues,
    this.onInsertDialogueAfter,
    this.onDuplicateRow,
    this.onDeleteRows,
  });

  final EditorProject project;
  final int activeScene;
  final bool compact;
  final int formVersion;
  final void Function(ScriptRowRef row, {String? speaker, String? text})
  onEditRow;
  final void Function(List<ScriptRowRef> rows, String speaker)
  onBatchReplaceSpeaker;
  final void Function(ScriptRowRef row) onJumpToRow;
  final void Function(String format) onExportScript;
  final void Function(int sceneIndex) onAppendDialogue;
  final void Function(int sceneIndex, List<(String, String)> dialogues)
  onAppendDialogues;
  final ValueChanged<ScriptRowRef>? onInsertDialogueAfter;
  final ValueChanged<ScriptRowRef>? onDuplicateRow;
  final ValueChanged<List<ScriptRowRef>>? onDeleteRows;

  @override
  State<EditorScriptView> createState() => EditorScriptViewState();
}

class EditorScriptViewState extends State<EditorScriptView> {
  final TextEditingController _search = TextEditingController();
  final TextEditingController _pasteDialoguesController =
      TextEditingController();
  final TextEditingController _batchSpeaker = TextEditingController();
  bool _onlyCurrentScene = false;

  @override
  void initState() {
    super.initState();
    _onlyCurrentScene = collectScriptRows(widget.project).length > 80;
  }

  final Set<String> _selectedKeys = {};

  @override
  void dispose() {
    _search.dispose();
    _pasteDialoguesController.dispose();
    _batchSpeaker.dispose();
    super.dispose();
  }

  String _rowId(ScriptRowRef row) =>
      '${row.sceneIndex}:${row.beatIndex}:${row.commandIndex}';
  final Map<String, ({ScriptRowRef row, String? speaker, String? text})>
  _pendingEdits = {};

  void _rememberEdit(ScriptRowRef row, {String? speaker, String? text}) {
    final id = _rowId(row);
    final previous = _pendingEdits[id];
    _pendingEdits[id] = (
      row: row,
      speaker: speaker ?? previous?.speaker,
      text: text ?? previous?.text,
    );
  }

  void _commitEdit(String id) {
    final pending = _pendingEdits.remove(id);
    if (pending != null) {
      widget.onEditRow(
        pending.row,
        speaker: pending.speaker,
        text: pending.text,
      );
    }
  }

  (String, bool)? _activeCell;

  void commitPendingEdits() {
    for (final id in _pendingEdits.keys.toList()) {
      _commitEdit(id);
    }
  }

  void _appendDialogue() {
    final sceneIndex = widget.activeScene;
    if (sceneIndex < 0 || sceneIndex >= widget.project.scenes.length) return;
    commitPendingEdits();
    final beatIndex = widget.project.scenes[sceneIndex].beats.length;
    final rowId = '$sceneIndex:$beatIndex:0';
    _search.clear();
    _onlyCurrentScene = true;
    widget.onAppendDialogue(sceneIndex);
    setState(() => _activeCell = (rowId, false));
  }

  Future<void> _pasteDialogues() async {
    _pasteDialoguesController.clear();
    final dialogues = await showAkDialog<List<(String, String)>>(
      context: context,
      builder: (context) => AkDialog(
        title: '粘贴多行对白',
        size: AkDialogSize.md,
        content: AkInput(
          key: const ValueKey('script-dialogue-paste-input'),
          minLines: 6,
          maxLines: 12,
          controller: _pasteDialoguesController,
          hintText: '每行一条，格式：说话人：台词；省略说话人时沿用上一位',
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(context),
            label: '取消',
          ),
          AkButton(
            key: const ValueKey('script-dialogue-paste-confirm'),
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            onPressed: () {
              final parsed = _parseDialoguePaste(
                _pasteDialoguesController.text,
              );
              if (parsed.isNotEmpty) Navigator.pop(context, parsed);
            },
            label: '导入对白',
          ),
        ],
      ),
    );
    if (!mounted || dialogues == null || dialogues.isEmpty) return;

    final sceneIndex = widget.activeScene;
    if (sceneIndex < 0 || sceneIndex >= widget.project.scenes.length) return;
    commitPendingEdits();
    final beatIndex = widget.project.scenes[sceneIndex].beats.length;
    final rowId = '$sceneIndex:$beatIndex:0';
    _search.clear();
    _onlyCurrentScene = true;
    widget.onAppendDialogues(sceneIndex, dialogues);
    setState(() => _activeCell = (rowId, false));
  }

  List<(String, String)> _parseDialoguePaste(String source) => [
    for (final line in source.split(RegExp(r'\r?\n')))
      if (line.trim().isNotEmpty)
        (
          line.contains('：')
              ? line.substring(0, line.indexOf('：')).trim()
              : line.contains(':')
              ? line.substring(0, line.indexOf(':')).trim()
              : '',
          line.contains('：')
              ? line.substring(line.indexOf('：') + 1).trim()
              : line.contains(':')
              ? line.substring(line.indexOf(':') + 1).trim()
              : line.trim(),
        ),
  ];

  Widget _editableCell(ScriptRowRef row, {required bool speaker}) {
    final c = AkControlTheme.colorsOf(context);
    final id = _rowId(row);
    final key = (id, speaker);
    final value = speaker ? row.speaker : row.text;
    if (_activeCell != key) {
      return InkWell(
        key: ValueKey(('script-cell', id, speaker)),
        hoverColor: c.bgHover,
        onTap: () {
          commitPendingEdits();
          setState(() => _activeCell = key);
        },
        child: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
          child: Text(
            value.isEmpty ? (speaker ? '旁白' : '编辑台词') : value,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: value.isEmpty ? c.fgSubtle : c.fg,
            ),
          ),
        ),
      );
    }
    void finish() {
      if (!mounted || _activeCell != key) return;
      _commitEdit(id);

      setState(() => _activeCell = null);
    }

    final pending = _pendingEdits[id];
    return Focus(
      onFocusChange: (focused) {
        if (!focused) finish();
      },
      child: TextFormField(
        key: ValueKey(('script-edit', id, speaker, widget.formVersion)),
        autofocus: true,
        initialValue: (speaker ? pending?.speaker : pending?.text) ?? value,
        decoration: InputDecoration(
          hintText: speaker ? '旁白' : null,
          isDense: true,
          border: const OutlineInputBorder(borderRadius: AkRadius.input),
        ),
        onChanged: (value) => speaker
            ? _rememberEdit(row, speaker: value)
            : _rememberEdit(row, text: value),
        onEditingComplete: finish,
      ),
    );
  }

  ({String speaker, String text}) _latestRowValues(
    ScriptRowRef row,
    Map<String, ({ScriptRowRef row, String? speaker, String? text})> pendingMap,
  ) {
    final pending = pendingMap[_rowId(row)];
    var speaker = row.speaker;
    var text = row.text;
    if (row.sceneIndex < widget.project.scenes.length) {
      final scene = widget.project.scenes[row.sceneIndex];
      if (row.beatIndex < scene.beats.length) {
        final beat = scene.beats[row.beatIndex];
        if (row.commandIndex < beat.commands.length) {
          final cmd = beat.commands[row.commandIndex];
          speaker = cmd.tag == 'dialogue' ? cmd.value('name') : '';
          text = cmd.value('text');
        }
      }
    }
    return (
      speaker: pending?.speaker ?? speaker,
      text: pending?.text ?? text,
    );
  }

  Future<void> _promptBatchReplaceSpeaker(List<ScriptRowRef> target) async {
    final pendingSnapshot = Map.of(_pendingEdits);
    commitPendingEdits();
    final initialSpeaker = target.length == 1
        ? _latestRowValues(target.first, pendingSnapshot).speaker
        : _batchSpeaker.text;
    final controller = TextEditingController(text: initialSpeaker);
    final speaker = await showAkDialog<String>(
      context: context,
      builder: (dialog) => AkDialog(
        title: '批量替换说话人（${target.length} 条）',
        size: AkDialogSize.sm,
        content: AkInput(
          key: const ValueKey('script-context-speaker-input'),
          controller: controller,
          autofocus: true,
          hintText: '输入新说话人（留空表示旁白）',
          onSubmitted: (v) => Navigator.pop(dialog, v.trim()),
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog),
            label: '取消',
          ),
          AkButton(
            key: const ValueKey('script-context-speaker-confirm'),
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(dialog, controller.text.trim()),
            label: '应用',
          ),
        ],
      ),
    );
    controller.dispose();
    if (!mounted || speaker == null) return;
    commitPendingEdits();
    widget.onBatchReplaceSpeaker(target, speaker);
  }

  Future<void> _copyRowsText(List<ScriptRowRef> target) async {
    final pendingSnapshot = Map.of(_pendingEdits);
    commitPendingEdits();
    final buffer = StringBuffer();
    for (var i = 0; i < target.length; i++) {
      final r = target[i];
      final latest = _latestRowValues(r, pendingSnapshot);
      if (i > 0) buffer.writeln();
      if (r.isDialogue && latest.speaker.trim().isNotEmpty) {
        buffer.write('${latest.speaker.trim()}：${latest.text}');
      } else {
        buffer.write(latest.text);
      }
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (mounted) {
      AkToast.show(
        context,
        target.length == 1 ? '已复制台词' : '已复制 ${target.length} 条台词',
      );
    }
  }

  List<ScriptRowRef> _filteredRows() {
    final all = collectScriptRows(
      widget.project,
      sceneIndex: _onlyCurrentScene ? widget.activeScene : null,
    );
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return all;
    return [
      for (final row in all)
        if (row.speaker.toLowerCase().contains(q) ||
            row.text.toLowerCase().contains(q) ||
            row.sceneTitle.toLowerCase().contains(q) ||
            row.beatTitle.toLowerCase().contains(q))
          row,
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (widget.compact) {
      return const AkEmpty(
        icon: Icons.table_rows_outlined,
        title: '剧本表格仅在桌面宽屏提供',
        message: '移动端请在演出台直接编辑对白，或在桌面端使用批量改词与导出台本。',
      );
    }

    final rows = _filteredRows();
    final validIds = {for (final r in rows) _rowId(r)};
    _selectedKeys.removeWhere((id) => !validIds.contains(id));
    final allSelected = rows.isNotEmpty && _selectedKeys.length == rows.length;
    final c = AkControlTheme.colorsOf(context);
    final headerStyle = TextStyle(
      fontFamily: AkTypography.sans,
      fontWeight: FontWeight.w600,
      fontSize: AkTypography.sm,
      color: c.fgSecondary,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 剧本台工具栏
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(bottom: BorderSide(color: c.borderSubtle)),
          ),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: AkSearch(
                  key: const ValueKey('script-search'),
                  controller: _search,
                  hintText: '搜索台词 / 说话人 / 分镜',
                  compact: true,
                  onChanged: (_) => setState(() {}),
                  onClear: () => setState(() {}),
                ),
              ),
              AkChip(
                label: '仅当前幕',
                selected: _onlyCurrentScene,
                onTap: () =>
                    setState(() => _onlyCurrentScene = !_onlyCurrentScene),
              ),
              Text(
                '已选 ${_selectedKeys.length} / ${rows.length} 条',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w600,
                  color: c.fgSecondary,
                ),
              ),
              if (_selectedKeys.isNotEmpty) ...[
                SizedBox(
                  width: 170,
                  child: AkInput(
                    key: const ValueKey('script-batch-speaker'),
                    controller: _batchSpeaker,
                    hintText: '批量替换说话人',
                    compact: true,
                  ),
                ),
                AkButton(
                  key: const ValueKey('script-batch-apply'),
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.sm,
                  onPressed: () {
                    commitPendingEdits();
                    final target = [
                      for (final r in rows)
                        if (_selectedKeys.contains(_rowId(r))) r,
                    ];
                    widget.onBatchReplaceSpeaker(
                      target,
                      _batchSpeaker.text.trim(),
                    );
                  },
                  label: '批量替换说话人',
                ),
              ],
              AkMenuButton<String>(
                tooltip: '导出台本',
                onSelected: widget.onExportScript,
                itemBuilder: (context) => const [
                  AkMenuEntry(
                    value: 'txt',
                    label: '导出台本 (.txt)',
                    icon: Icons.description_outlined,
                  ),
                  AkMenuEntry(
                    value: 'csv',
                    label: '导出对白表 (.csv)',
                    icon: Icons.table_chart_outlined,
                  ),
                  AkMenuEntry(
                    value: 'srt',
                    label: '导出字幕 (.srt)',
                    icon: Icons.subtitles_outlined,
                  ),
                ],
                child: Container(
                  height: AkSizing.buttonHeight(AkControlSize.sm),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: c.bgSurface2,
                    border: Border.all(color: c.borderStrong),
                    borderRadius: AkRadius.none,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.download_outlined,
                        size: 15,
                        color: c.fgSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '导出台本',
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.sm,
                          fontWeight: FontWeight.w600,
                          color: c.fg,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              AkButton(
                key: const ValueKey('script-append-dialogue'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: _appendDialogue,
                icon: Icons.add,
                label: '追加新对白',
              ),
              AkButton(
                key: const ValueKey('script-paste-dialogues'),
                variant: AkButtonVariant.standard,
                size: AkControlSize.sm,
                onPressed: _pasteDialogues,
                icon: Icons.content_paste,
                label: '粘贴多行对白',
              ),
            ],
          ),
        ),
        // 表头
        Container(
          decoration: BoxDecoration(
            color: c.bgSurface2,
            border: Border(bottom: BorderSide(color: c.border)),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              SizedBox(
                width: 36,
                child: Center(
                  child: AkCheckbox(
                    key: const ValueKey('script-select-all'),
                    value: allSelected,
                    tristate: true,
                    onChanged: rows.isEmpty
                        ? null
                        : (_) => setState(() {
                            if (allSelected) {
                              _selectedKeys.clear();
                            } else {
                              _selectedKeys
                                ..clear()
                                ..addAll(validIds);
                            }
                          }),
                  ),
                ),
              ),
              SizedBox(
                width: 165,
                child: Text('位置（幕 / 分镜）', style: headerStyle),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 150,
                child: Text('说话人', style: headerStyle),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '台词 / 舞台文字（点击行内编辑 · 右键行操作）',
                  style: headerStyle,
                ),
              ),
            ],
          ),
        ),
        // 表格主体
        Expanded(
          child: AkContextMenuRegion<String>(
            key: const ValueKey('script-empty-context'),
            enableLongPress: true,
            itemBuilder: (_, _) => [
              const AkMenuEntry.header('剧本台'),
              const AkMenuEntry(
                value: 'append',
                label: '追加新对白',
                icon: Icons.add,
              ),
              const AkMenuEntry(
                value: 'paste',
                label: '粘贴多行对白…',
                icon: Icons.content_paste,
              ),
              const AkMenuEntry.divider(),
              const AkMenuEntry(
                value: 'export_txt',
                label: '导出台本 (.txt)',
                icon: Icons.description_outlined,
              ),
              const AkMenuEntry(
                value: 'export_csv',
                label: '导出对白表 (.csv)',
                icon: Icons.table_chart_outlined,
              ),
              const AkMenuEntry(
                value: 'export_srt',
                label: '导出字幕 (.srt)',
                icon: Icons.subtitles_outlined,
              ),
            ],
            onSelected: (action) {
              switch (action) {
                case 'append':
                  _appendDialogue();
                case 'paste':
                  unawaited(_pasteDialogues());
                case 'export_txt':
                  widget.onExportScript('txt');
                case 'export_csv':
                  widget.onExportScript('csv');
                case 'export_srt':
                  widget.onExportScript('srt');
              }
            },
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      '没有匹配的台词',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.md,
                        color: c.fgMuted,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => const AkDivider(),
                    itemBuilder: (context, index) {
                      final row = rows[index];
                      final id = _rowId(row);
                      final checked = _selectedKeys.contains(id);
                      final beat = widget
                          .project
                          .scenes[row.sceneIndex]
                          .beats[row.beatIndex];
                      final isMulti = checked && _selectedKeys.length > 1;
                      final targetRows = isMulti
                          ? [
                              for (final r in rows)
                                if (_selectedKeys.contains(_rowId(r))) r,
                            ]
                          : [row];
                      final hasDialogueTarget = targetRows.any(
                        (r) => r.isDialogue,
                      );
                      return AkContextMenuRegion<String>(
                        key: ValueKey(('script-row', id)),
                        behavior: HitTestBehavior.opaque,
                        enableLongPress: true,
                        onBeforeOpen: (_) => commitPendingEdits(),
                        itemBuilder: (_, _) => [
                          AkMenuEntry.header(
                            isMulti
                                ? '已选 ${targetRows.length} 条台词'
                                : '${row.sceneTitle} / ${row.beatTitle} · #${row.commandIndex + 1}',
                          ),
                          if (!isMulti) ...[
                            const AkMenuEntry(
                              value: 'jump',
                              label: '定位到演出台',
                              icon: Icons.open_in_new,
                            ),
                            if (widget.onInsertDialogueAfter != null)
                              const AkMenuEntry(
                                value: 'insert_after',
                                label: '在此后插入对白',
                                icon: Icons.add_comment_outlined,
                              ),
                            if (widget.onDuplicateRow != null)
                              const AkMenuEntry(
                                value: 'duplicate',
                                label: '创建副本',
                                icon: Icons.copy_all,
                              ),
                            if (row.isDialogue)
                              AkMenuEntry(
                                value: 'select_same_speaker',
                                label:
                                    '选中「${row.speaker.isEmpty ? '旁白' : row.speaker}」全部行',
                                icon: Icons.group_outlined,
                              ),
                            const AkMenuEntry.divider(),
                          ],
                          AkMenuEntry(
                            value: 'batch_speaker',
                            label: isMulti
                                ? '批量替换已选 ${targetRows.length} 条说话人…'
                                : '替换说话人…',
                            icon: Icons.record_voice_over_outlined,
                            enabled: hasDialogueTarget,
                          ),
                          AkMenuEntry(
                            value: 'copy_text',
                            label: isMulti
                                ? '复制已选 ${targetRows.length} 条台词'
                                : '复制台词文本',
                            icon: Icons.copy,
                          ),
                          if (isMulti)
                            const AkMenuEntry(
                              value: 'clear_selection',
                              label: '取消选择',
                              icon: Icons.deselect,
                            ),
                          if (widget.onDeleteRows != null) ...[
                            const AkMenuEntry.divider(),
                            AkMenuEntry(
                              value: 'delete',
                              label: isMulti
                                  ? '删除已选 ${targetRows.length} 条'
                                  : '删除此行',
                              icon: Icons.delete_outline,
                              danger: true,
                            ),
                          ],
                        ],
                        onSelected: (action) {
                          switch (action) {
                            case 'jump':
                              commitPendingEdits();
                              widget.onJumpToRow(row);
                            case 'insert_after':
                              commitPendingEdits();
                              widget.onInsertDialogueAfter?.call(row);
                            case 'duplicate':
                              commitPendingEdits();
                              widget.onDuplicateRow?.call(row);
                            case 'select_same_speaker':
                              setState(() {
                                _selectedKeys
                                  ..clear()
                                  ..addAll([
                                    for (final r in rows)
                                      if (r.isDialogue &&
                                          r.speaker == row.speaker)
                                        _rowId(r),
                                  ]);
                              });
                            case 'batch_speaker':
                              unawaited(_promptBatchReplaceSpeaker(targetRows));
                            case 'copy_text':
                              unawaited(_copyRowsText(targetRows));
                            case 'clear_selection':
                              setState(_selectedKeys.clear);
                            case 'delete':
                              commitPendingEdits();
                              widget.onDeleteRows?.call(targetRows);
                              if (isMulti) setState(_selectedKeys.clear);
                          }
                        },
                        child: Container(
                          color: checked ? c.accentSubtle : null,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              SizedBox(
                                width: 36,
                                child: Center(
                                  child: AkCheckbox(
                                    value: checked,
                                    onChanged: (v) => setState(() {
                                      if (v == true) {
                                        _selectedKeys.add(id);
                                      } else {
                                        _selectedKeys.remove(id);
                                      }
                                    }),
                                  ),
                                ),
                              ),
                              SizedBox(
                                width: 165,
                                child: InkWell(
                                  onTap: () => widget.onJumpToRow(row),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Container(
                                            width: 8,
                                            height: 8,
                                            margin: const EdgeInsets.only(
                                              right: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AkMarkerColors.resolve(
                                                beat.marker.color,
                                                c,
                                              ),
                                              shape: BoxShape.circle,
                                            ),
                                          ),
                                          Expanded(
                                            child: Text(
                                              '${row.sceneTitle} / ${row.beatTitle}',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontFamily: AkTypography.sans,
                                                fontSize: AkTypography.sm,
                                                color: c.fg,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      Text(
                                        '指令 #${row.commandIndex + 1}',
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.overline,
                                          color: c.fgMuted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 150,
                                child: row.isDialogue
                                    ? _editableCell(row, speaker: true)
                                    : Text(
                                        '舞台文字',
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.sm,
                                          color: c.fgMuted,
                                        ),
                                      ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: _editableCell(row, speaker: false),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }
}

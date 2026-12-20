import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 剧本台跨工作区持久化状态（由 `_StoryEditorPageState` 持有并随作品切换重置）。
class ScriptWorkspaceState {
  ScriptWorkspaceState();

  final TextEditingController searchController = TextEditingController();
  final TextEditingController replaceController = TextEditingController();
  final TextEditingController batchSpeakerController = TextEditingController();

  String? _projectId;
  bool? onlyCurrentScene;
  bool replaceExpanded = false;
  ScriptReplaceScope replaceScope = ScriptReplaceScope.project;
  ScriptReplaceField replaceField = ScriptReplaceField.all;
  bool caseSensitive = false;
  final Set<String> selectedKeys = {};
  int activeMatchIndex = 0;

  ({int sceneIndex, Set<int> beatIndices})? importedFilter;
  bool filterImportedOnly = false;
  String? importNotice;
  String? lastUndoHint;

  /// 确保切换作品时重置筛选、勾选与提示状态，但在同一作品内切换工作区时完整保留。
  void syncProject(EditorProject project) {
    if (_projectId == project.id) return;
    _projectId = project.id;
    searchController.clear();
    replaceController.clear();
    batchSpeakerController.clear();
    onlyCurrentScene = collectScriptRows(project).length > 80;
    replaceExpanded = false;
    replaceScope = ScriptReplaceScope.project;
    replaceField = ScriptReplaceField.all;
    caseSensitive = false;
    selectedKeys.clear();
    activeMatchIndex = 0;
    importedFilter = null;
    filterImportedOnly = false;
    importNotice = null;
    lastUndoHint = null;
  }

  void clearImportNotice() {
    importNotice = null;
    if (!filterImportedOnly) {
      importedFilter = null;
    }
  }

  void setImportedBeats(int sceneIndex, Set<int> beatIndices, String notice) {
    importedFilter = (sceneIndex: sceneIndex, beatIndices: beatIndices);
    filterImportedOnly = false;
    importNotice = notice;
  }

  void clearUndoHint() {
    lastUndoHint = null;
  }

  void dispose() {
    searchController.dispose();
    replaceController.dispose();
    batchSpeakerController.dispose();
  }
}

/// 剧本台：对白表格、查找替换、分支结构行预览与多镜粘贴导入（桌面端优先）。
class EditorScriptView extends StatefulWidget {
  const EditorScriptView({
    super.key,
    required this.project,
    required this.activeScene,
    required this.activeBeat,
    required this.compact,
    required this.formVersion,
    required this.state,
    required this.canUndo,
    required this.onUndo,
    required this.onEditRow,
    required this.onBatchReplaceSpeaker,
    required this.onReplaceMatch,
    required this.onReplaceAllMatches,
    required this.onJumpToRow,
    required this.onJumpToStructure,
    required this.onExportScript,
    required this.onAppendDialogue,
    required this.onAppendDialogueGroups,
    this.onInsertDialogueAfter,
    this.onDuplicateRow,
    this.onDeleteRows,
  });

  final EditorProject project;
  final int activeScene;
  final int activeBeat;
  final bool compact;
  final int formVersion;
  final ScriptWorkspaceState state;
  final bool canUndo;
  final VoidCallback onUndo;
  final void Function(ScriptRowRef row, {String? speaker, String? text})
  onEditRow;
  final void Function(List<ScriptRowRef> rows, String speaker)
  onBatchReplaceSpeaker;
  final void Function(ScriptReplaceMatch match, String replacement)
  onReplaceMatch;
  final void Function(
    String query,
    String replacement,
    ScriptReplaceScope scope,
    ScriptReplaceField field,
    bool caseSensitive,
  )
  onReplaceAllMatches;
  final void Function(ScriptRowRef row) onJumpToRow;
  final void Function(int sceneIndex, int beatIndex, int commandIndex)
  onJumpToStructure;
  final void Function(String format) onExportScript;
  final void Function(int sceneIndex) onAppendDialogue;
  final void Function(
    int sceneIndex,
    int beatIndex,
    List<ScriptPasteBeatGroup> groups,
    ScriptPasteSplitMode mode,
  )
  onAppendDialogueGroups;
  final ValueChanged<ScriptRowRef>? onInsertDialogueAfter;
  final ValueChanged<ScriptRowRef>? onDuplicateRow;
  final ValueChanged<List<ScriptRowRef>>? onDeleteRows;

  @override
  State<EditorScriptView> createState() => EditorScriptViewState();
}

class EditorScriptViewState extends State<EditorScriptView> {
  final ScrollController _listScroll = ScrollController();
  final Map<String, GlobalKey> _entryKeys = {};
  final Map<String, ({ScriptRowRef row, String? speaker, String? text})>
  _pendingEdits = {};
  (String, bool)? _activeCell;

  ScriptWorkspaceState get _state => widget.state;
  TextEditingController get _search => _state.searchController;
  TextEditingController get _replace => _state.replaceController;
  TextEditingController get _batchSpeaker => _state.batchSpeakerController;
  Set<String> get _selectedKeys => _state.selectedKeys;

  bool get _onlyCurrentScene =>
      _state.onlyCurrentScene ??
      (collectScriptRows(widget.project).length > 80);

  @override
  void initState() {
    super.initState();
    _state.syncProject(widget.project);
  }

  @override
  void didUpdateWidget(EditorScriptView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.project.id != widget.project.id) {
      _pendingEdits.clear();
      _activeCell = null;
      _entryKeys.clear();
      _state.syncProject(widget.project);
    }
  }

  @override
  void dispose() {
    _listScroll.dispose();
    super.dispose();
  }

  String _rowId(ScriptRowRef row) =>
      '${row.sceneIndex}:${row.beatIndex}:${row.commandIndex}';

  String _entryId(ScriptTableEntry entry) => entry.isBeatBreak
      ? 'beat:${entry.sceneIndex}:${entry.beatIndex}'
      : '${entry.sceneIndex}:${entry.beatIndex}:${entry.commandIndex}';

  void _rememberEdit(ScriptRowRef row, {String? speaker, String? text}) {
    final id = _rowId(row);
    final previous = _pendingEdits[id];
    _pendingEdits[id] = (
      row: row,
      speaker: speaker ?? previous?.speaker,
      text: text ?? previous?.text,
    );
  }

  bool _hasRealChange(ScriptRowRef row, {String? speaker, String? text}) {
    if (row.sceneIndex < 0 || row.sceneIndex >= widget.project.scenes.length) {
      return false;
    }
    final scene = widget.project.scenes[row.sceneIndex];
    if (row.beatIndex < 0 || row.beatIndex >= scene.beats.length) return false;
    final beat = scene.beats[row.beatIndex];
    if (row.commandIndex < 0 || row.commandIndex >= beat.commands.length) {
      return false;
    }
    final cmd = beat.commands[row.commandIndex];
    final currentSpeaker = cmd.tag == 'dialogue' ? cmd.value('name') : '';
    final currentText = cmd.value('text');
    final speakerChanged =
        cmd.tag == 'dialogue' && speaker != null && speaker != currentSpeaker;
    final textChanged = text != null && text != currentText;
    return speakerChanged || textChanged;
  }

  void _commitEdit(String id) {
    final pending = _pendingEdits.remove(id);
    if (pending == null) return;
    if (!_hasRealChange(
      pending.row,
      speaker: pending.speaker,
      text: pending.text,
    )) {
      return;
    }
    widget.onEditRow(pending.row, speaker: pending.speaker, text: pending.text);
  }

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
    _state.filterImportedOnly = false;
    _state.onlyCurrentScene = true;
    widget.onAppendDialogue(sceneIndex);
    setState(() => _activeCell = (rowId, false));
  }

  String _lastSpeakerInScene(int sceneIndex) {
    if (sceneIndex < 0 || sceneIndex >= widget.project.scenes.length) return '';
    return widget.project.scenes[sceneIndex].beats
            .expand((beat) => beat.commands)
            .where((command) => command.tag == 'dialogue')
            .map((command) => command.value('name'))
            .where((name) => name.isNotEmpty)
            .lastOrNull ??
        '';
  }

  Future<void> _pasteDialogues() async {
    final sceneIndex = widget.activeScene;
    if (sceneIndex < 0 || sceneIndex >= widget.project.scenes.length) return;
    final beatIndex = widget.activeBeat.clamp(
      0,
      widget.project.scenes[sceneIndex].beats.length - 1,
    );
    final result =
        await showAkDialog<
          ({List<ScriptPasteBeatGroup> groups, ScriptPasteSplitMode mode})
        >(
          context: context,
          builder: (context) => _ScriptPasteDialog(
            initialSpeaker: _lastSpeakerInScene(sceneIndex),
            currentBeatTitle:
                widget.project.scenes[sceneIndex].beats[beatIndex].title,
          ),
        );
    if (!mounted || result == null || result.groups.isEmpty) return;

    commitPendingEdits();
    final targetScene = widget.project.scenes[sceneIndex];
    final firstNewBeat = result.mode == ScriptPasteSplitMode.currentBeat
        ? beatIndex
        : targetScene.beats.length;
    final firstNewCmd = result.mode == ScriptPasteSplitMode.currentBeat
        ? targetScene.beats[beatIndex].commands.length
        : 0;
    final rowId = '$sceneIndex:$firstNewBeat:$firstNewCmd';

    // 导入后不强制开启「仅当前幕」，仅清空搜索词并交由顶部提示条提供「仅看本次导入」快捷切换。
    _search.clear();
    _state.filterImportedOnly = false;
    widget.onAppendDialogueGroups(
      sceneIndex,
      beatIndex,
      result.groups,
      result.mode,
    );
    setState(() => _activeCell = (rowId, false));
  }

  List<ScriptReplaceMatch> _currentMatches() {
    final query = _search.text;
    if (query.isEmpty) return const [];
    return findScriptMatches(
      widget.project,
      query,
      scope: _state.replaceScope,
      field: _state.replaceField,
      sceneIndex: widget.activeScene,
      caseSensitive: _state.caseSensitive,
    );
  }

  void _stepMatch(int delta, List<ScriptReplaceMatch> matches) {
    if (matches.isEmpty) return;
    final next =
        (_state.activeMatchIndex + delta + matches.length) % matches.length;
    final match = matches[next];
    final relaxed = _releaseHiddenFilters(match);
    setState(() => _state.activeMatchIndex = next);
    if (relaxed.isNotEmpty) {
      AkToast.show(context, '已解除${relaxed.join('、')}，定位到第 ${next + 1} 处命中');
    }
    _scrollToEntryKey(match.rowKey);
  }

  /// 命中行若被「仅当前幕」「仅看本次导入」隐藏，先解除冲突筛选，返回被解除的筛选名。
  List<String> _releaseHiddenFilters(ScriptReplaceMatch match) {
    final relaxed = <String>[];
    if (_onlyCurrentScene && match.row.sceneIndex != widget.activeScene) {
      _state.onlyCurrentScene = false;
      relaxed.add('「仅当前幕」');
    }
    final imported = _state.importedFilter;
    final hiddenByImport =
        _state.filterImportedOnly &&
        (imported == null ||
            imported.sceneIndex != match.row.sceneIndex ||
            !imported.beatIndices.contains(match.row.beatIndex));
    if (hiddenByImport) {
      _state.filterImportedOnly = false;
      relaxed.add('「仅看本次导入」');
    }
    return relaxed;
  }

  /// 当前表格实际列出的台词行 id 集合。
  Set<String> _visibleRowIds() => {
    for (final entry in _filteredEntries())
      if (entry.isEditable) _rowId(entry.row!),
  };

  void _scrollToEntryKey(String entryId) {
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealEntry(entryId));
  }

  /// 懒加载列表中先按索引估算跳转，再用已构建条目的实测行高修正，直到目标行进入视口。
  Future<void> _revealEntry(String entryId) async {
    for (var attempt = 0; attempt < 6; attempt++) {
      if (!mounted) return;
      final ctx = _entryKeys[entryId]?.currentContext;
      if (ctx != null) {
        if (!ctx.mounted) return;
        await Scrollable.ensureVisible(
          ctx,
          alignment: 0.3,
          duration: const Duration(milliseconds: 150),
        );
        return;
      }
      if (!_listScroll.hasClients) return;
      final pos = _listScroll.position;
      final entries = _filteredEntries();
      final target = entries.indexWhere(
        (entry) => entry.isEditable && _rowId(entry.row!) == entryId,
      );
      if (target < 0) return;
      var destination =
          pos.maxScrollExtent * target / math.max(1, entries.length - 1);
      final built = <(int, double)>[];
      for (var i = 0; i < entries.length; i++) {
        final entry = entries[i];
        if (!entry.isEditable) continue;
        final key = _entryKeys[_rowId(entry.row!)];
        final offset = key == null ? null : _documentOffset(key);
        if (offset != null) built.add((i, offset));
      }
      if (built.length >= 2) {
        built.sort((a, b) => a.$1.compareTo(b.$1));
        var lower = built.length - 2;
        for (var i = 0; i < built.length - 1; i++) {
          if (built[i + 1].$1 >= target) {
            lower = i;
            break;
          }
        }
        final (i1, o1) = built[lower];
        final (i2, o2) = built[lower + 1];
        final perRow = (o2 - o1) / math.max(1, i2 - i1);
        destination = o1 + (target - i1) * perRow;
      }
      pos.jumpTo(destination.clamp(0.0, pos.maxScrollExtent));
      if (!WidgetsBinding.instance.hasScheduledFrame) return;
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  double? _documentOffset(GlobalKey key) {
    final box = key.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    return RenderAbstractViewport.maybeOf(box)
        ?.getOffsetToReveal(box, 0)
        .offset;
  }

  /// 判断指定行是否真正位于当前列表可视区域内（排除懒加载未构建及仅留在 cacheExtent 中的屏外行）。
  bool _isEntryInViewport(String entryId) {
    final ctx = _entryKeys[entryId]?.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final box = ctx.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null || !_listScroll.hasClients) return true;
    final itemTop = viewport.getOffsetToReveal(box, 0.0).offset;
    final itemBottom = itemTop + box.size.height;
    final scrollOffset = _listScroll.offset;
    final viewportEnd = scrollOffset + _listScroll.position.viewportDimension;
    return itemBottom > scrollOffset + 1 && itemTop < viewportEnd - 1;
  }

  void _replaceCurrentMatch(List<ScriptReplaceMatch> matches) {
    if (matches.isEmpty) return;
    final idx = _state.activeMatchIndex.clamp(0, matches.length - 1);
    final match = matches[idx];
    // 只在命中行位于当前筛选列表且真正处于视口内时才执行替换，避免盲改隐藏行或滚出屏幕的行。
    if (!_visibleRowIds().contains(match.rowKey) ||
        !_isEntryInViewport(match.rowKey)) {
      final relaxed = _releaseHiddenFilters(match);
      setState(() {});
      _scrollToEntryKey(match.rowKey);
      AkToast.show(
        context,
        relaxed.isEmpty
            ? '命中行不在当前视口，已滚动定位，请确认后再点替换当前'
            : '命中行被${relaxed.join('、')}隐藏，已解除筛选并定位',
      );
      return;
    }
    commitPendingEdits();
    widget.onReplaceMatch(match, _replace.text);
    setState(() {
      if (idx >= matches.length - 1) {
        _state.activeMatchIndex = 0;
      }
    });
  }

  Future<void> _previewAndReplaceAll() async {
    final query = _search.text;
    if (query.isEmpty) return;
    commitPendingEdits();
    final replacement = _replace.text;
    final preview = applyScriptReplaceAll(
      widget.project,
      query,
      replacement,
      scope: _state.replaceScope,
      field: _state.replaceField,
      sceneIndex: widget.activeScene,
      caseSensitive: _state.caseSensitive,
      maxSamples: 5,
    );
    if (preview.replacedCount == 0) {
      AkToast.show(context, '当前范围内没有可替换的匹配项');
      return;
    }

    final scopeLabel = _state.replaceScope == ScriptReplaceScope.project
        ? '整部作品'
        : '当前幕';
    final fieldLabel = switch (_state.replaceField) {
      ScriptReplaceField.all => '全部（说话人与台词）',
      ScriptReplaceField.text => '仅台词',
      ScriptReplaceField.speaker => '仅说话人',
    };

    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (dialog) {
        final c = AkControlTheme.colorsOf(dialog);
        return AkDialog(
          title: '预览并全部替换',
          size: AkDialogSize.md,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AkNotice(
                tone: AkNoticeTone.warning,
                text:
                    '将把「$query」替换为「$replacement」，共 ${preview.replacedCount} 处'
                    '（涉及 ${preview.affectedRows} 行）。本次操作将合并为单步撤销记录。',
              ),
              const SizedBox(height: AkSpacing.s2),
              Text(
                '作用域：$scopeLabel  ·  字段：$fieldLabel'
                '${_state.caseSensitive ? '  ·  区分大小写' : ''}',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  color: c.fgSecondary,
                ),
              ),
              const SizedBox(height: AkSpacing.s2),
              Text(
                '样例预览（最多 5 行）',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.sm,
                  fontWeight: FontWeight.w600,
                  color: c.fg,
                ),
              ),
              const SizedBox(height: 6),
              Container(
                constraints: const BoxConstraints(maxHeight: 180),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: c.bgInset,
                  border: Border.all(color: c.border),
                  borderRadius: AkRadius.none,
                ),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: preview.previewSamples.length,
                  separatorBuilder: (_, _) => const Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: AkDivider(),
                  ),
                  itemBuilder: (_, i) => Text(
                    preview.previewSamples[i],
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: AkTypography.sans,
                      fontSize: AkTypography.sm,
                      color: c.fg,
                    ),
                  ),
                ),
              ),
            ],
          ),
          actions: [
            AkButton(
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialog, false),
              label: '取消',
            ),
            AkButton(
              key: const ValueKey('script-replace-all-confirm'),
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialog, true),
              label: '确认全部替换',
            ),
          ],
        );
      },
    );

    if (!mounted || confirmed != true) return;
    widget.onReplaceAllMatches(
      query,
      replacement,
      _state.replaceScope,
      _state.replaceField,
      _state.caseSensitive,
    );
    setState(() => _state.activeMatchIndex = 0);
  }

  Widget _editableCell(ScriptRowRef row, {required bool speaker}) {
    final c = AkControlTheme.colorsOf(context);
    final id = _rowId(row);
    final key = (id, speaker);
    final value = speaker ? row.speaker : row.text;
    if (_activeCell != key) {
      return MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          key: ValueKey(('script-cell', id, speaker)),
          behavior: HitTestBehavior.opaque,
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
        ),
      );
    }
    void finish() {
      if (!mounted || _activeCell != key) return;
      _commitEdit(id);
      setState(() => _activeCell = null);
    }

    final pending = _pendingEdits[id];
    return _ScriptInlineCellEditor(
      key: ValueKey(('script-edit-wrap', id, speaker, widget.formVersion)),
      fieldKey: ValueKey(('script-edit', id, speaker, widget.formVersion)),
      initialValue: (speaker ? pending?.speaker : pending?.text) ?? value,
      hintText: speaker ? '旁白' : null,
      onChanged: (value) => speaker
          ? _rememberEdit(row, speaker: value)
          : _rememberEdit(row, text: value),
      onFinish: finish,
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
    return (speaker: pending?.speaker ?? speaker, text: pending?.text ?? text);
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

  List<ScriptTableEntry> _filteredEntries() {
    final all = collectScriptTableEntries(
      widget.project,
      sceneIndex: _onlyCurrentScene ? widget.activeScene : null,
    );
    final imported = _state.filterImportedOnly ? _state.importedFilter : null;
    final scoped = imported == null
        ? all
        : [
            for (final entry in all)
              if (entry.sceneIndex == imported.sceneIndex &&
                  imported.beatIndices.contains(entry.beatIndex))
                entry,
          ];
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return scoped;

    // 筛选匹配条目，并仅保留包含命中项的分镜分割条。
    final matched = <ScriptTableEntry>[];
    final matchedBeats = <(int, int)>{};
    for (final entry in scoped) {
      if (entry.isBeatBreak) continue;
      final hit = entry.isEditable
          ? (entry.row!.speaker.toLowerCase().contains(q) ||
                entry.row!.text.toLowerCase().contains(q) ||
                entry.sceneTitle.toLowerCase().contains(q) ||
                entry.beatTitle.toLowerCase().contains(q))
          : (entry.summary.toLowerCase().contains(q) ||
                entry.sceneTitle.toLowerCase().contains(q) ||
                entry.beatTitle.toLowerCase().contains(q));
      if (hit) {
        matched.add(entry);
        matchedBeats.add((entry.sceneIndex, entry.beatIndex));
      }
    }
    return [
      for (final entry in scoped)
        if (entry.isBeatBreak
            ? matchedBeats.contains((entry.sceneIndex, entry.beatIndex))
            : matched.contains(entry))
          entry,
    ];
  }

  Widget _buildReplaceBar(List<ScriptReplaceMatch> matches) {
    final c = AkControlTheme.colorsOf(context);
    final hasQuery = _search.text.isNotEmpty;
    final safeIdx = matches.isEmpty
        ? 0
        : _state.activeMatchIndex.clamp(0, matches.length - 1);
    final countText = !hasQuery
        ? '输入关键词查找'
        : matches.isEmpty
        ? '0 处'
        : '第 ${safeIdx + 1} / ${matches.length} 处';
    final scopeLabel = _state.replaceScope == ScriptReplaceScope.project
        ? '整部作品'
        : '当前幕';
    final activeMatch = matches.isEmpty ? null : matches[safeIdx];
    final activeVisible =
        activeMatch != null && _visibleRowIds().contains(activeMatch.rowKey);
    // 作用域与表格实际显示范围不一致时明确提示，跳转命中会自动解除「仅当前幕」。
    final scopeHint =
        '搜索范围：$scopeLabel'
        '${_onlyCurrentScene && _state.replaceScope == ScriptReplaceScope.project ? '（表格仅显示当前幕）' : ''}';

    return Container(
      key: const ValueKey('script-replace-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border(bottom: BorderSide(color: c.borderSubtle)),
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 190,
            child: AkInput(
              key: const ValueKey('script-replace-input'),
              controller: _replace,
              hintText: '替换为…',
              compact: true,
              onChanged: (_) => setState(() {}),
            ),
          ),
          AkSegmentedControl<ScriptReplaceScope>(
            key: const ValueKey('script-replace-scope'),
            selected: _state.replaceScope,
            height: AkSizing.buttonHeight(AkControlSize.sm),
            onChanged: (value) => setState(() {
              _state.replaceScope = value;
              _state.activeMatchIndex = 0;
            }),
            segments: const [
              AkSegment(
                key: ValueKey('script-replace-scope-project'),
                value: ScriptReplaceScope.project,
                label: '整部作品',
              ),
              AkSegment(
                key: ValueKey('script-replace-scope-scene'),
                value: ScriptReplaceScope.currentScene,
                label: '当前幕',
              ),
            ],
          ),
          AkSegmentedControl<ScriptReplaceField>(
            key: const ValueKey('script-replace-field'),
            selected: _state.replaceField,
            height: AkSizing.buttonHeight(AkControlSize.sm),
            onChanged: (value) => setState(() {
              _state.replaceField = value;
              _state.activeMatchIndex = 0;
            }),
            segments: const [
              AkSegment(
                key: ValueKey('script-replace-field-all'),
                value: ScriptReplaceField.all,
                label: '全部',
              ),
              AkSegment(
                key: ValueKey('script-replace-field-text'),
                value: ScriptReplaceField.text,
                label: '台词',
              ),
              AkSegment(
                key: ValueKey('script-replace-field-speaker'),
                value: ScriptReplaceField.speaker,
                label: '说话人',
              ),
            ],
          ),
          Text(
            scopeHint,
            key: const ValueKey('script-replace-scope-hint'),
            style: AkTypography.tabular.copyWith(
              fontSize: AkTypography.overline,
              color: c.fgMuted,
            ),
          ),
          AkChip(
            key: const ValueKey('script-replace-case'),
            label: '区分大小写',
            selected: _state.caseSensitive,
            onTap: () => setState(() {
              _state.caseSensitive = !_state.caseSensitive;
              _state.activeMatchIndex = 0;
            }),
          ),
          Text(
            countText,
            key: const ValueKey('script-replace-count'),
            style: AkTypography.tabular.copyWith(
              fontSize: AkTypography.sm,
              fontWeight: FontWeight.w600,
              color: hasQuery && matches.isEmpty ? c.warning : c.fgSecondary,
            ),
          ),
          if (hasQuery && matches.isNotEmpty && !activeVisible)
            Text(
              '命中行被筛选隐藏，点上一处/下一处定位',
              key: const ValueKey('script-replace-hidden-hint'),
              style: AkTypography.tabular.copyWith(
                fontSize: AkTypography.overline,
                fontWeight: FontWeight.w600,
                color: c.warning,
              ),
            ),
          AkIconButton(
            key: const ValueKey('script-replace-prev'),
            icon: Icons.keyboard_arrow_up,
            tooltip: '上一处',
            size: AkControlSize.sm,
            onPressed: matches.isEmpty ? null : () => _stepMatch(-1, matches),
          ),
          AkIconButton(
            key: const ValueKey('script-replace-next'),
            icon: Icons.keyboard_arrow_down,
            tooltip: '下一处',
            size: AkControlSize.sm,
            onPressed: matches.isEmpty ? null : () => _stepMatch(1, matches),
          ),
          AkButton(
            key: const ValueKey('script-replace-one'),
            variant: AkButtonVariant.standard,
            size: AkControlSize.sm,
            label: '替换当前',
            onPressed: matches.isEmpty || !activeVisible
                ? null
                : () => _replaceCurrentMatch(matches),
          ),
          AkButton(
            key: const ValueKey('script-replace-all-preview'),
            variant: AkButtonVariant.primary,
            size: AkControlSize.sm,
            label: '预览并全部替换',
            onPressed: matches.isEmpty ? null : _previewAndReplaceAll,
          ),
        ],
      ),
    );
  }

  Widget _buildBeatBreakRow(ScriptTableEntry entry) {
    final c = AkControlTheme.colorsOf(context);
    final beat = widget.project.scenes[entry.sceneIndex].beats[entry.beatIndex];
    final key = _entryKeys.putIfAbsent(_entryId(entry), GlobalKey.new);
    return MouseRegion(
      key: key,
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey(('script-beat-break', entry.sceneIndex, entry.beatIndex)),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          commitPendingEdits();
          widget.onJumpToStructure(
            entry.sceneIndex,
            entry.beatIndex,
            beat.commands.isEmpty ? -1 : 0,
          );
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
          decoration: BoxDecoration(
            color: c.bgSurface2,
            border: Border(
              left: BorderSide(
                color: AkMarkerColors.resolve(beat.marker.color, c),
                width: 3,
              ),
            ),
          ),
          child: Row(
            children: [
              Icon(Icons.movie_outlined, size: 13, color: c.fgMuted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${entry.sceneTitle} / ${entry.beatTitle}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.overline,
                    fontWeight: FontWeight.w700,
                    color: c.fgSecondary,
                  ),
                ),
              ),
              Text(
                '${beat.commands.length} 条指令 · 点击到演出台',
                style: TextStyle(
                  fontFamily: AkTypography.sans,
                  fontSize: AkTypography.overline,
                  color: c.fgSubtle,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStructureRow(ScriptTableEntry entry) {
    final c = AkControlTheme.colorsOf(context);
    final id = _entryId(entry);
    final key = _entryKeys.putIfAbsent(id, GlobalKey.new);
    final (tagLabel, tone, accent, icon) = switch (entry.kind) {
      ScriptTableEntryKind.decision => (
        '分支选项',
        AkTagTone.warningSoft,
        c.warning,
        Icons.alt_route,
      ),
      ScriptTableEntryKind.predicate => (
        entry.summary == '分支汇合' ? '分支汇合' : '分支条件',
        entry.summary == '分支汇合' ? AkTagTone.subtle : AkTagTone.accentSoft,
        entry.summary == '分支汇合' ? c.fgMuted : c.accent,
        entry.summary == '分支汇合' ? Icons.merge_type : Icons.call_split,
      ),
      _ => ('跳转标签', AkTagTone.subtle, c.fgSecondary, Icons.label_outline),
    };

    return MouseRegion(
      key: key,
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: ValueKey(('script-structure-row', id)),
        behavior: HitTestBehavior.opaque,
        onTap: () {
          commitPendingEdits();
          widget.onJumpToStructure(
            entry.sceneIndex,
            entry.beatIndex,
            entry.commandIndex,
          );
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: c.bgInset,
            border: Border(left: BorderSide(color: accent, width: 3)),
          ),
          child: Row(
            children: [
              const SizedBox(width: 36),
              SizedBox(
                width: 165,
                child: Row(
                  children: [
                    Icon(icon, size: 14, color: accent),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        '指令 #${entry.commandIndex + 1} · 只读',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: AkTypography.sans,
                          fontSize: AkTypography.overline,
                          color: c.fgMuted,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 150,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AkTag(tagLabel, tone: tone),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.kind == ScriptTableEntryKind.predicate &&
                          entry.summary == '分支汇合'
                      ? '所有分支路径在此汇合'
                      : entry.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w600,
                    color: c.fgSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '演出台编辑 →',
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
    );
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

    final entries = _filteredEntries();
    final rows = [
      for (final entry in entries)
        if (entry.isEditable) entry.row!,
    ];
    final validIds = {for (final r in rows) _rowId(r)};
    _selectedKeys.removeWhere((id) => !validIds.contains(id));
    final allSelected = rows.isNotEmpty && _selectedKeys.length == rows.length;
    final matches = _state.replaceExpanded
        ? _currentMatches()
        : const <ScriptReplaceMatch>[];
    final activeMatchRowKey = matches.isEmpty
        ? null
        : matches[_state.activeMatchIndex.clamp(0, matches.length - 1)].rowKey;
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
                  hintText: '搜索台词 / 说话人 / 分支 / 分镜',
                  compact: true,
                  onChanged: (_) => setState(() => _state.activeMatchIndex = 0),
                  onClear: () => setState(() => _state.activeMatchIndex = 0),
                ),
              ),
              AkChip(
                key: const ValueKey('script-replace-toggle'),
                label: '替换',
                icon: Icons.find_replace,
                selected: _state.replaceExpanded,
                onTap: () => setState(() {
                  _state.replaceExpanded = !_state.replaceExpanded;
                  _state.activeMatchIndex = 0;
                }),
              ),
              AkChip(
                key: const ValueKey('script-only-scene'),
                label: '仅当前幕',
                selected: _onlyCurrentScene,
                onTap: () => setState(
                  () => _state.onlyCurrentScene = !_onlyCurrentScene,
                ),
              ),
              if (_state.importedFilter != null)
                AkChip(
                  key: const ValueKey('script-imported-chip'),
                  label: '仅看本次导入',
                  selected: _state.filterImportedOnly,
                  onTap: () => setState(
                    () =>
                        _state.filterImportedOnly = !_state.filterImportedOnly,
                  ),
                  onDeleted: () => setState(() {
                    _state.filterImportedOnly = false;
                    _state.importedFilter = null;
                    _state.importNotice = null;
                  }),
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
        // 查找替换展开条
        if (_state.replaceExpanded) _buildReplaceBar(matches),
        // 导入提示条（提供「仅看本次导入」快捷切换）
        if (_state.importNotice != null)
          AkNotice(
            key: const ValueKey('script-import-banner'),
            tone: AkNoticeTone.success,
            text: _state.importNotice!,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_state.importedFilter != null)
                  AkButton(
                    key: const ValueKey('script-import-filter-btn'),
                    variant: AkButtonVariant.standard,
                    size: AkControlSize.xs,
                    label: _state.filterImportedOnly ? '显示全部' : '仅看本次导入',
                    onPressed: () => setState(
                      () => _state.filterImportedOnly =
                          !_state.filterImportedOnly,
                    ),
                  ),
                const SizedBox(width: 6),
                AkIconButton(
                  tooltip: '关闭提示',
                  size: AkControlSize.xs,
                  icon: Icons.close,
                  onPressed: () => setState(_state.clearImportNotice),
                ),
              ],
            ),
          ),
        // 提交撤销反馈条
        if (_state.lastUndoHint != null)
          AkNotice(
            key: const ValueKey('script-undo-banner'),
            tone: AkNoticeTone.info,
            text: _state.lastUndoHint!,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.canUndo)
                  AkButton(
                    key: const ValueKey('script-undo-btn'),
                    variant: AkButtonVariant.standard,
                    size: AkControlSize.xs,
                    icon: Icons.undo,
                    label: '撤销',
                    onPressed: () {
                      commitPendingEdits();
                      widget.onUndo();
                    },
                  ),
                const SizedBox(width: 6),
                AkIconButton(
                  tooltip: '关闭提示',
                  size: AkControlSize.xs,
                  icon: Icons.close,
                  onPressed: () => setState(_state.clearUndoHint),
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
              SizedBox(width: 150, child: Text('说话人 / 类型', style: headerStyle)),
              const SizedBox(width: 8),
              Expanded(
                child: Text('台词 / 分支结构（点击行内编辑 · 右键行操作）', style: headerStyle),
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
            child: entries.isEmpty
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
                    controller: _listScroll,
                    key: const ValueKey('script-table-list'),
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const AkDivider(),
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      if (entry.isBeatBreak) {
                        return _buildBeatBreakRow(entry);
                      }
                      if (entry.isStructure) {
                        return _buildStructureRow(entry);
                      }
                      final row = entry.row!;
                      final id = _rowId(row);
                      final entryKey = _entryKeys.putIfAbsent(
                        id,
                        GlobalKey.new,
                      );
                      final checked = _selectedKeys.contains(id);
                      final isMatchHighlight = activeMatchRowKey == id;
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
                        child: KeyedSubtree(
                          key: isMatchHighlight
                              ? ValueKey(('script-match', id))
                              : null,
                          child: Container(
                            key: entryKey,
                            decoration: BoxDecoration(
                              color: checked
                                  ? c.accentSubtle
                                  : isMatchHighlight
                                  ? c.warningBg
                                  : null,
                              border: isMatchHighlight
                                  ? Border(
                                      left: BorderSide(
                                        color: c.warning,
                                        width: 3,
                                      ),
                                    )
                                  : null,
                            ),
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
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.click,
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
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
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontFamily:
                                                        AkTypography.sans,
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

/// 剧本台单元格内联编辑器：挂载时显式请求焦点，避免被外层快捷键 Focus 抢占。
class _ScriptInlineCellEditor extends StatefulWidget {
  const _ScriptInlineCellEditor({
    super.key,
    required this.fieldKey,
    required this.initialValue,
    required this.onChanged,
    required this.onFinish,
    this.hintText,
  });

  final Key fieldKey;
  final String initialValue;
  final ValueChanged<String> onChanged;
  final VoidCallback onFinish;
  final String? hintText;

  @override
  State<_ScriptInlineCellEditor> createState() =>
      _ScriptInlineCellEditorState();
}

class _ScriptInlineCellEditorState extends State<_ScriptInlineCellEditor> {
  final FocusNode _focusNode = FocusNode();
  bool _hadFocus = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_handleFocusChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_focusNode.hasFocus) {
        _focusNode.requestFocus();
      }
    });
  }

  void _handleFocusChange() {
    if (_focusNode.hasFocus) {
      _hadFocus = true;
    } else if (_hadFocus) {
      widget.onFinish();
    }
  }

  @override
  void dispose() {
    _focusNode.removeListener(_handleFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return TextFormField(
      key: widget.fieldKey,
      focusNode: _focusNode,
      autofocus: true,
      initialValue: widget.initialValue,
      decoration: InputDecoration(
        hintText: widget.hintText,
        isDense: true,
        border: const OutlineInputBorder(borderRadius: AkRadius.input),
      ),
      onChanged: widget.onChanged,
      onEditingComplete: widget.onFinish,
      onFieldSubmitted: (_) => widget.onFinish(),
    );
  }
}

/// 多行粘贴预览对话框：双区输入与实时解析表 + 四种成镜策略。
class _ScriptPasteDialog extends StatefulWidget {
  const _ScriptPasteDialog({
    required this.initialSpeaker,
    required this.currentBeatTitle,
  });

  final String initialSpeaker;
  final String currentBeatTitle;

  @override
  State<_ScriptPasteDialog> createState() => _ScriptPasteDialogState();
}

class _ScriptPasteDialogState extends State<_ScriptPasteDialog> {
  final TextEditingController _input = TextEditingController();
  final TextEditingController _everyN = TextEditingController(text: '4');
  ScriptPasteSplitMode _mode = ScriptPasteSplitMode.blankLine;

  @override
  void dispose() {
    _input.dispose();
    _everyN.dispose();
    super.dispose();
  }

  int get _linesPerBeat =>
      (int.tryParse(_everyN.text.trim()) ?? 4).clamp(1, 50);

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final groups = parseScriptPaste(
      _input.text,
      mode: _mode,
      linesPerBeat: _linesPerBeat,
      initialSpeaker: widget.initialSpeaker,
    );
    final allLines = flattenPasteLines(groups);
    final warningCount = allLines.where((l) => l.isWarning).length;
    final inheritedCount = allLines.where((l) => l.inheritedSpeaker).length;

    Widget inputPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '输入文本',
          style: TextStyle(
            fontFamily: AkTypography.sans,
            fontSize: AkTypography.sm,
            fontWeight: FontWeight.w700,
            color: c.fg,
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: AkInput(
            key: const ValueKey('script-dialogue-paste-input'),
            controller: _input,
            minLines: 8,
            maxLines: null,
            hintText:
                '每行一条，格式：说话人：台词\n'
                '省略说话人将自动沿用上一位\n'
                '空行分隔分镜，或使用【分镜名】标记',
            onChanged: (_) => setState(() {}),
          ),
        ),
      ],
    );

    Widget previewPane = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              '实时解析预览（${allLines.length} 句 · ${groups.length} 个分镜）',
              key: const ValueKey('script-paste-summary'),
              style: TextStyle(
                fontFamily: AkTypography.sans,
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w700,
                color: c.fg,
              ),
            ),
            if (inheritedCount > 0)
              AkTag('继承 $inheritedCount 行', tone: AkTagTone.accentSoft),
            if (warningCount > 0)
              AkTag('异常 $warningCount 行', tone: AkTagTone.warningSoft),
          ],
        ),
        const SizedBox(height: 6),
        Expanded(
          child: Container(
            key: const ValueKey('script-paste-preview'),
            decoration: BoxDecoration(
              color: c.bgInset,
              border: Border.all(color: c.border),
              borderRadius: AkRadius.none,
            ),
            child: allLines.isEmpty
                ? Center(
                    child: Text(
                      '在左侧输入多行对白后，此处实时预览分镜与说话人解析结果',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.sm,
                        color: c.fgMuted,
                      ),
                    ),
                  )
                : ListView(
                    padding: const EdgeInsets.all(6),
                    children: [
                      for (final (gi, group) in groups.indexed) ...[
                        Container(
                          margin: EdgeInsets.only(top: gi == 0 ? 0 : 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: c.bgSurface2,
                            border: Border(
                              left: BorderSide(color: c.accent, width: 3),
                            ),
                          ),
                          child: Text(
                            _mode == ScriptPasteSplitMode.currentBeat
                                ? '追加至当前分镜：${widget.currentBeatTitle}'
                                : group.title ??
                                      '新分镜 ${gi + 1}（${group.lines.length} 句）',
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.overline,
                              fontWeight: FontWeight.w700,
                              color: c.fgSecondary,
                            ),
                          ),
                        ),
                        for (final line in group.lines)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 5,
                            ),
                            decoration: BoxDecoration(
                              color: line.isWarning
                                  ? c.warningBg
                                  : line.inheritedSpeaker
                                  ? c.infoBg
                                  : null,
                              border: Border(
                                bottom: BorderSide(color: c.borderSubtle),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: Text(
                                    '#${line.lineNumber}',
                                    style: AkTypography.tabular.copyWith(
                                      fontSize: AkTypography.overline,
                                      color: c.fgMuted,
                                    ),
                                  ),
                                ),
                                SizedBox(
                                  width: 110,
                                  child: Wrap(
                                    spacing: 4,
                                    runSpacing: 2,
                                    crossAxisAlignment:
                                        WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        line.resolvedSpeaker.isEmpty
                                            ? '旁白'
                                            : line.resolvedSpeaker,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.sm,
                                          fontWeight: FontWeight.w600,
                                          color: line.inheritedSpeaker
                                              ? c.info
                                              : c.fg,
                                        ),
                                      ),
                                      if (line.inheritedSpeaker)
                                        const AkTag(
                                          '继承',
                                          tone: AkTagTone.accentSoft,
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        line.text.isEmpty ? '（空台词）' : line.text,
                                        style: TextStyle(
                                          fontFamily: AkTypography.sans,
                                          fontSize: AkTypography.sm,
                                          color: line.isWarning
                                              ? c.warning
                                              : c.fg,
                                        ),
                                      ),
                                      if (line.warningMessage != null)
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 2,
                                          ),
                                          child: Text(
                                            '⚠ ${line.warningMessage}',
                                            style: TextStyle(
                                              fontFamily: AkTypography.sans,
                                              fontSize: AkTypography.overline,
                                              color: c.warning,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
          ),
        ),
      ],
    );

    return AkDialog(
      title: '粘贴多行对白',
      subtitle: '实时预览说话人继承与异常行，并选择自动成镜策略',
      size: AkDialogSize.xl,
      content: SizedBox(
        height: 410,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxWidth >= 680) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 4, child: inputPane),
                        const SizedBox(width: 12),
                        Expanded(flex: 6, child: previewPane),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 4, child: inputPane),
                      const SizedBox(height: 10),
                      Expanded(flex: 6, child: previewPane),
                    ],
                  );
                },
              ),
            ),
            const SizedBox(height: 12),
            const AkDivider(),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '成镜策略',
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w700,
                    color: c.fgSecondary,
                  ),
                ),
                AkChip(
                  key: const ValueKey('script-paste-mode-current'),
                  label: '全部追加至当前分镜',
                  selected: _mode == ScriptPasteSplitMode.currentBeat,
                  onTap: () =>
                      setState(() => _mode = ScriptPasteSplitMode.currentBeat),
                ),
                AkChip(
                  key: const ValueKey('script-paste-mode-blank'),
                  label: '按空行自动拆分为多个分镜（推荐）',
                  selected: _mode == ScriptPasteSplitMode.blankLine,
                  onTap: () =>
                      setState(() => _mode = ScriptPasteSplitMode.blankLine),
                ),
                AkChip(
                  key: const ValueKey('script-paste-mode-everyn'),
                  label: '每 N 句自动成镜',
                  selected: _mode == ScriptPasteSplitMode.everyNLines,
                  onTap: () =>
                      setState(() => _mode = ScriptPasteSplitMode.everyNLines),
                ),
                if (_mode == ScriptPasteSplitMode.everyNLines)
                  SizedBox(
                    width: 64,
                    child: AkInput(
                      key: const ValueKey('script-paste-every-n'),
                      controller: _everyN,
                      compact: true,
                      keyboardType: TextInputType.number,
                      hintText: '4',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                AkChip(
                  key: const ValueKey('script-paste-mode-marker'),
                  label: '按【分镜名】标记成镜',
                  selected: _mode == ScriptPasteSplitMode.marker,
                  onTap: () =>
                      setState(() => _mode = ScriptPasteSplitMode.marker),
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
          onPressed: () => Navigator.pop(context),
          label: '取消',
        ),
        AkButton(
          key: const ValueKey('script-dialogue-paste-confirm'),
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          onPressed: allLines.isEmpty
              ? null
              : () => Navigator.pop(context, (groups: groups, mode: _mode)),
          label: '导入对白',
        ),
      ],
    );
  }
}

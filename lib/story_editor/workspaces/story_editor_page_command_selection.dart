// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorPageCommandSelection on _StoryEditorPageState {
  EditorProject _withCommands(List<EditCommand> next) =>
      _withBeat(beat.copyWith(commands: next));

  void _selectBeat(int index, {int? sceneIndex}) =>
      _navigateTo(sceneIndex ?? _scene, index, commandIndex: -1);

  // —— 播放头与传输控制（P0-1 / P0-2）——

  /// 当前分镜的停顿点，不为绘制传输条编译全作品。
  List<int> _stopIndexes() {
    final stops = <int>[];
    for (final (i, command) in beat.commands.indexed) {
      final isStop = switch (command.tag) {
        'dialogue' => command.value('text').isNotEmpty,
        'aside' || 'multiline' || 'endtip' => command.raw != null,
        'decision' => command.value('options').isNotEmpty,
        _ => false,
      };
      if (isStop) stops.add(i);
    }
    return stops;
  }

  int get _beatLength => beat.commands.length;

  void _selectCommand(int index) {
    if (_beatLength == 0) return;
    _commitPendingEdits();
    final clamped = index.clamp(-1, _beatLength - 1);
    setState(() {
      _command = clamped;
      _selectedCommands
        ..clear()
        ..addAll(clamped >= 0 ? [clamped] : const []);
      _selectionAnchor = clamped >= 0 ? clamped : null;
      _multiSelect = false;
      _typing = null;
      _formVersion++;
    });
  }

  /// 多选点击：支持单击、Shift 连续区间选、Ctrl/⌘ 增减单条（P0-3）。
  ///
  /// [openInspectorIfSelected] 为 true 时（移动端），再次点击已选中行会打开底部属性抽屉。
  void _onTapCommandRow(int index, {bool openInspectorIfSelected = false}) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    final shift =
        keys.contains(LogicalKeyboardKey.shiftLeft) ||
        keys.contains(LogicalKeyboardKey.shiftRight);
    final ctrl =
        keys.contains(LogicalKeyboardKey.controlLeft) ||
        keys.contains(LogicalKeyboardKey.controlRight) ||
        keys.contains(LogicalKeyboardKey.metaLeft) ||
        keys.contains(LogicalKeyboardKey.metaRight);
    if (shift && _selectionAnchor != null) {
      _commitPendingEdits();
      final start = math.min(_selectionAnchor!, index);
      final end = math.max(_selectionAnchor!, index);
      setState(() {
        _selectedCommands
          ..clear()
          ..addAll([for (var i = start; i <= end; i++) i]);
        _command = index;
        _multiSelect = true;
        _mobileInspectorOpen = false;
        _typing = null;
        _formVersion++;
      });
      return;
    }
    if (ctrl) {
      _toggleMultiCommand(index, keepExisting: true);
      return;
    }
    if (openInspectorIfSelected && !_multiSelect && index == _command) {
      _openMobileInspectorSheet();
      return;
    }
    _selectCommand(index);
  }

  /// 长按、勾选或 Ctrl 点击增减选中（含移动端轻量多选）。
  ///
  /// [keepExisting] 为 true 时（如桌面按 Ctrl 点击另一行）保留当前已激活指令，
  /// 使单选态直接过渡为两条累加多选；长按或直接点复选框则只以目标行开启多选。
  void _toggleMultiCommand(int index, {bool keepExisting = false}) {
    if (index < 0 || index >= _beatLength) return;
    _commitPendingEdits();
    setState(() {
      if (!_multiSelect) {
        _multiSelect = true;
        _mobileInspectorOpen = false;
        final existing = keepExisting && _command >= 0 && _command < _beatLength
            ? _command
            : null;
        _selectedCommands.clear();
        if (existing != null) _selectedCommands.add(existing);
        _selectedCommands.add(index);
        _command = index;
        _selectionAnchor = existing ?? index;
      } else if (_selectedCommands.contains(index)) {
        _selectedCommands.remove(index);
        if (_multiSelect = _selectedCommands.isNotEmpty) {
          if (_command == index) {
            _command = _selectedCommands.last;
          }
        } else if (_command == index) {
          _command = -1;
        }
      } else {
        _selectedCommands.add(index);
        _command = index;
        _selectionAnchor ??= index;
      }
      _typing = null;
      _formVersion++;
    });
  }

  void _selectAllCommands() {
    if (_beatLength == 0) return;
    _commitPendingEdits();
    setState(() {
      _selectedCommands
        ..clear()
        ..addAll([for (var i = 0; i < _beatLength; i++) i]);
      _command = _beatLength - 1;
      _selectionAnchor = 0;
      _multiSelect = true;
      _typing = null;
      _formVersion++;
    });
  }

  void _invertCommandSelection() {
    if (_beatLength == 0) return;
    _commitPendingEdits();
    setState(() {
      final next = <int>{
        for (var i = 0; i < _beatLength; i++)
          if (!_selectedCommands.contains(i)) i,
      };
      _selectedCommands
        ..clear()
        ..addAll(next);
      _command = next.isEmpty ? -1 : next.last;
      _selectionAnchor = next.isEmpty ? null : next.first;
      _multiSelect = next.isNotEmpty;
      _typing = null;
      _formVersion++;
    });
  }

  void _clearMultiSelection() {
    _commitPendingEdits();
    setState(() {
      _selectedCommands.clear();
      if (_command >= 0 && _command < _beatLength) {
        _selectedCommands.add(_command);
      }
      _selectionAnchor = _command >= 0 ? _command : null;
      _multiSelect = false;
      _formVersion++;
    });
  }

  List<int> _effectiveSelectedSorted() {
    if (_selectedCommands.isNotEmpty) {
      final sorted =
          _selectedCommands.where((i) => i >= 0 && i < _beatLength).toList()
            ..sort();
      if (sorted.isNotEmpty) return sorted;
    }
    if (_command >= 0 && _command < _beatLength) return [_command];
    return const [];
  }

  void _copySelectedCommands({bool cut = false}) {
    _commitPendingEdits();
    final indices = _effectiveSelectedSorted();
    if (indices.isEmpty) return;
    _sharedCommandClipboard = [for (final i in indices) beat.commands[i]];
    if (cut) {
      final removeSet = indices.toSet();
      final next = [
        for (var i = 0; i < beat.commands.length; i++)
          if (!removeSet.contains(i)) beat.commands[i],
      ];
      _change(
        _withCommands(next),
        selected: next.isEmpty ? -1 : math.min(indices.first, next.length - 1),
      );
      _toast('已剪切 ${indices.length} 条指令');
    } else {
      _toast('已复制 ${indices.length} 条指令');
    }
  }

  void _pasteClipboardCommands({int? after}) {
    _commitPendingEdits();
    if (_sharedCommandClipboard.isEmpty) {
      _toast('剪贴板为空');
      return;
    }
    final anchor = after ?? _command;
    final insertAt = anchor < 0
        ? beat.commands.length
        : (anchor + 1).clamp(0, beat.commands.length);
    final next = [...beat.commands]
      ..insertAll(insertAt, _sharedCommandClipboard);
    final pastedSet = {
      for (var i = 0; i < _sharedCommandClipboard.length; i++) insertAt + i,
    };
    _change(
      _withCommands(next),
      selected: insertAt + _sharedCommandClipboard.length - 1,
      selectedSet: pastedSet,
    );
    _toast('已粘贴 ${_sharedCommandClipboard.length} 条指令');
  }

  void _duplicateSelectedCommands() {
    _commitPendingEdits();
    final indices = _effectiveSelectedSorted();
    if (indices.isEmpty) return;
    var contiguous = true;
    for (var k = 1; k < indices.length; k++) {
      if (indices[k] != indices[k - 1] + 1) {
        contiguous = false;
        break;
      }
    }
    if (contiguous) {
      final copies = [for (final i in indices) beat.commands[i]];
      final insertAt = indices.last + 1;
      final next = [...beat.commands]..insertAll(insertAt, copies);
      final dupSet = {for (var i = 0; i < copies.length; i++) insertAt + i};
      _change(
        _withCommands(next),
        selected: insertAt + copies.length - 1,
        selectedSet: dupSet,
      );
      _toast('已复制 ${copies.length} 条指令');
      return;
    }
    // 非连续多选时，在每条选中项各自之后插入副本，保持原有上下文顺序（S-05 / P1-3）。
    final selectedSet = indices.toSet();
    final next = <EditCommand>[];
    final dupSet = <int>{};
    for (var i = 0; i < beat.commands.length; i++) {
      final cmd = beat.commands[i];
      next.add(cmd);
      if (selectedSet.contains(i)) {
        dupSet.add(next.length);
        next.add(cmd);
      }
    }
    final lastDup = dupSet.isEmpty ? -1 : dupSet.last;
    _change(
      _withCommands(next),
      selected: lastDup,
      selectedSet: dupSet,
    );
    _toast('已复制 ${indices.length} 条指令');
  }

  void _deleteSelectedCommands() {
    _commitPendingEdits();
    final indices = _effectiveSelectedSorted();
    if (indices.isEmpty) return;
    final removeSet = indices.toSet();
    final next = [
      for (var i = 0; i < beat.commands.length; i++)
        if (!removeSet.contains(i)) beat.commands[i],
    ];
    _change(
      _withCommands(next),
      selected: next.isEmpty ? -1 : math.min(indices.first, next.length - 1),
    );
    _toast('已删除 ${indices.length} 条指令');
  }


  void _updateManyCommands(Set<int> indices, Map<String, String> values) {
    if (indices.isEmpty) return;
    final next = [...beat.commands];
    for (final i in indices) {
      if (i < 0 || i >= next.length) continue;
      if (next[i].raw != null) continue;
      next[i] = next[i].withArgs(values);
    }
    _change(_withCommands(next), selectedSet: indices);
  }

  void _resetCurrentCommand() {
    final current = command;
    if (current == null || current.raw != null) return;
    final definition = editorFields[current.tag];
    if (definition == null) return;
    final defaults = EditCommand(current.tag, {
      for (final field in definition.$2)
        if (field.initial.isNotEmpty) field.key: field.initial,
    });
    _change(
      _withCommands([...beat.commands]..[_command] = defaults),
      selected: _command,
    );
    AkToast.show(
      context,
      '已重置参数',
      tone: AkToastTone.info,
      actionLabel: '撤销',
      onAction: () => _history(redo: false),
    );
  }
}

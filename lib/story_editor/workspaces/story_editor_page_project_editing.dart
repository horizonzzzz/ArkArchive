// ignore_for_file: invalid_use_of_protected_member

part of '../story_editor_page.dart';

extension _StoryEditorPageProjectEditing on _StoryEditorPageState {
  Future<void> _handleInheritedStageDrag(StageInheritedRequest req) async {
    String? choice;
    switch (widget.settings.editorInheritedDragAction) {
      case EditorInheritedDragAction.gotoSource:
        choice = 'goto';
      case EditorInheritedDragAction.override:
        choice = 'override';
      case EditorInheritedDragAction.ask:
        choice = await showAkDialog<String>(
          context: context,
          builder: (dialog) => AkDialog(
            title: '「${req.label}」继承自前序分镜',
            size: AkDialogSize.md,
            content: Text(
              '该对象由「${project.scenes[req.sourceScene].title} / '
              '${project.scenes[req.sourceScene].beats[req.sourceBeat].title}」继承而来。\n'
              '拖动只改变当前分镜的落点，请选择如何记录这次调整。',
            ),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialog, 'goto'),
                label: '仅跳转，放弃拖动',
              ),
              AkButton(
                variant: AkButtonVariant.standard,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialog, 'modify'),
                label: '修改来源（可撤销）',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialog, 'override'),
                label: '在当前分镜插入覆盖指令',
              ),
            ],
          ),
        );
    }
    if (!mounted || choice == null) return;
    if (choice == 'goto') {
      _gotoInheritedSource(
        req.sourceScene,
        req.sourceBeat,
        req.sourceCommand,
        showToast:
            widget.settings.editorInheritedDragAction ==
            EditorInheritedDragAction.gotoSource,
      );
      return;
    }
    if (choice == 'modify') {
      _modifyInheritedSource(req);
      return;
    }
    _overrideInheritedStage(req);
  }

  void _gotoInheritedSource(
    int sourceScene,
    int sourceBeat,
    int sourceCommand, {
    bool showToast = false,
  }) {
    final keepBoardSource = _workspace == _EditorWorkspace.board;
    _navigateTo(sourceScene, sourceBeat, commandIndex: sourceCommand);
    if (keepBoardSource) {
      setState(() {
        _timelineSource = (
          scene: sourceScene,
          beat: sourceBeat,
          command: sourceCommand,
        );
      });
    }
    if (showToast) {
      _toast('已跳转到继承来源指令');
    }
  }

  Future<void> _overrideInheritedStage(StageInheritedRequest req) async {
    // 继承拖动的落点来自来源指令的坐标，_command<0 时落在当前轨首条之前（第 0 位）。
    final insertAt = _command < 0
        ? 0
        : (_command + 1).clamp(0, beat.commands.length);
    final sourceBeatCommands =
        project.scenes[req.sourceScene].beats[req.sourceBeat].commands;
    final sourceCmd =
        req.sourceCommand >= 0 && req.sourceCommand < sourceBeatCommands.length
        ? sourceBeatCommands[req.sourceCommand]
        : EditCommand(req.tag, {
            if (req.slot.isNotEmpty) 'slot': req.slot,
            if (req.keyName.isNotEmpty)
              (req.tag == 'charslot' ? 'name' : 'image'): req.keyName,
          });
    final next = [...beat.commands]
      ..insert(insertAt, sourceCmd.withArgs(req.values));
    _change(
      _withCommands(next),
      selected: insertAt,
      timelineSource: _workspace == _EditorWorkspace.board
          ? (scene: _scene, beat: _beat, command: insertAt)
          : null,
    );
    _toast('已在当前分镜插入覆盖指令');
  }

  /// 把拖动后的新坐标写回继承来源指令；只改一条来源指令，由 _change 记录撤销。
  void _modifyInheritedSource(StageInheritedRequest req) {
    if (req.sourceCommand < 0) {
      _gotoInheritedSource(req.sourceScene, req.sourceBeat, req.sourceCommand);
      return;
    }
    final sourceScene = project.scenes[req.sourceScene];
    final sourceBeat = sourceScene.beats[req.sourceBeat];
    if (req.sourceCommand >= sourceBeat.commands.length) {
      _gotoInheritedSource(req.sourceScene, req.sourceBeat, req.sourceCommand);
      _toast('来源指令已不存在，仅跳转');
      return;
    }
    final commands = [...sourceBeat.commands];
    commands[req.sourceCommand] = commands[req.sourceCommand].withArgs(
      req.values,
    );
    final beats = [...sourceScene.beats];
    beats[req.sourceBeat] = sourceBeat.copyWith(commands: commands);
    final scenes = [...project.scenes];
    scenes[req.sourceScene] = sourceScene.copyWith(beats: beats);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: req.sourceScene,
      beatIndex: req.sourceBeat,
      selected: req.sourceCommand,
      timelineSource: _workspace == _EditorWorkspace.board
          ? (
              scene: req.sourceScene,
              beat: req.sourceBeat,
              command: req.sourceCommand,
            )
          : null,
    );
    _toast('已修改继承来源的坐标，可撤销');
  }

  Future<void> _sceneActionAt(int si, String action) async {
    _commitPendingEdits();
    if (si < 0 || si >= project.scenes.length) return;
    if (action == 'add_beat') {
      _addBeatToScene(si);
      return;
    }
    final original = project;
    final targetScene = project.scenes[si];
    if (action == 'add' || action == 'rename') {
      final name = await _title(
        action == 'add' ? '新建幕' : '重命名幕',
        action == 'add'
            ? '第 ${project.scenes.length + 1} 幕'
            : targetScene.title,
      );
      if (!mounted || name == null || !identical(original, project)) return;
      if (action == 'add') {
        _change(
          project.copyWith(
            scenes: [
              ...project.scenes,
              EditorScene(name, const [StoryBeat('分镜 1')]),
            ],
          ),
          sceneIndex: project.scenes.length,
          beatIndex: 0,
          selected: -1,
        );
      } else {
        _change(_withScene(targetScene.copyWith(title: name), si));
      }
      return;
    }
    final scenes = [...project.scenes];
    if (action == 'delete') {
      if (scenes.length == 1) return;
      scenes.removeAt(si);
      final nextScene = math.min(_scene == si ? si : _scene, scenes.length - 1);
      _change(
        project.copyWith(scenes: scenes),
        sceneIndex: nextScene,
        beatIndex: 0,
        selected: -1,
      );
    } else if (action == 'duplicate') {
      scenes.insert(
        si + 1,
        targetScene.copyWith(
          title: '${targetScene.title} 副本'.characters.take(120).toString(),
        ),
      );
      _change(
        project.copyWith(scenes: scenes),
        sceneIndex: si + 1,
        beatIndex: 0,
        selected: -1,
      );
    } else if (action == 'up' || action == 'down') {
      final target = si + (action == 'up' ? -1 : 1);
      if (target < 0 || target >= scenes.length) return;
      scenes.insert(target, scenes.removeAt(si));
      _change(project.copyWith(scenes: scenes), sceneIndex: target);
    }
  }

  Future<void> _beatActionAt(int si, int bi, String action) async {
    _commitPendingEdits();
    if (si < 0 || si >= project.scenes.length) return;
    final targetScene = project.scenes[si];
    if (bi < 0 || bi >= targetScene.beats.length) return;
    final targetBeat = targetScene.beats[bi];
    final beats = [...targetScene.beats];
    if (action == 'add' || action == 'duplicate') {
      final index = bi + 1;
      beats.insert(
        index,
        action == 'add'
            ? StoryBeat('分镜 ${beats.length + 1}')
            : targetBeat.copyWith(
                title: '${targetBeat.title} 副本'.characters.take(120).toString(),
              ),
      );
      _change(
        _withScene(targetScene.copyWith(beats: beats), si),
        sceneIndex: si,
        beatIndex: index,
        selected: -1,
      );
    } else if (action == 'rename') {
      final original = project;
      final name = await _title('重命名分镜', targetBeat.title);
      if (mounted && name != null && identical(original, project)) {
        _change(
          _withBeat(
            targetBeat.copyWith(title: name),
            sceneIndex: si,
            beatIndex: bi,
          ),
        );
      }
    } else if (action == 'delete') {
      if (beats.length == 1) return;
      beats.removeAt(bi);
      _change(
        _withScene(targetScene.copyWith(beats: beats), si),
        sceneIndex: si,
        beatIndex: math.min(bi, beats.length - 1),
        selected: -1,
      );
    } else if (action == 'up' || action == 'down') {
      final target = bi + (action == 'up' ? -1 : 1);
      if (target < 0 || target >= beats.length) return;
      beats.insert(target, beats.removeAt(bi));
      _change(
        _withScene(targetScene.copyWith(beats: beats), si),
        sceneIndex: si,
        beatIndex: target,
      );
    }
  }

  void _addBeatToScene(int si) {
    if (si < 0 || si >= project.scenes.length) return;
    final targetScene = project.scenes[si];
    final beats = [
      ...targetScene.beats,
      StoryBeat('分镜 ${targetScene.beats.length + 1}'),
    ];
    _change(
      _withScene(targetScene.copyWith(beats: beats), si),
      sceneIndex: si,
      beatIndex: beats.length - 1,
      selected: -1,
    );
  }

  void _moveBeatTo(BeatRef from, int toScene, int toBeat) {
    _commitPendingEdits();
    if (from.scene < 0 ||
        from.scene >= project.scenes.length ||
        toScene < 0 ||
        toScene >= project.scenes.length) {
      return;
    }
    final scenes = [
      for (final s in project.scenes) s.copyWith(beats: [...s.beats]),
    ];
    final srcBeats = scenes[from.scene].beats;
    if (from.beat < 0 || from.beat >= srcBeats.length) return;
    if (from.scene != toScene && srcBeats.length <= 1) {
      _toast('每一幕至少需要保留一个分镜');
      return;
    }
    final moved = srcBeats.removeAt(from.beat);
    final dstBeats = scenes[toScene].beats;
    final insertAt = toBeat.clamp(0, dstBeats.length);
    dstBeats.insert(insertAt, moved);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: toScene,
      beatIndex: insertAt,
      selected: -1,
    );
  }

  void _duplicateBeats(List<BeatRef> refs) {
    if (refs.isEmpty) return;
    final scenes = [
      for (final s in project.scenes) s.copyWith(beats: [...s.beats]),
    ];
    final sorted = [...refs]
      ..sort((a, b) {
        final s = b.scene.compareTo(a.scene);
        return s != 0 ? s : b.beat.compareTo(a.beat);
      });
    for (final ref in sorted) {
      if (ref.scene >= scenes.length) continue;
      final list = scenes[ref.scene].beats;
      if (ref.beat >= list.length) continue;
      final orig = list[ref.beat];
      list.insert(
        ref.beat + 1,
        orig.copyWith(
          title: '${orig.title} 副本'.characters.take(120).toString(),
        ),
      );
    }
    _change(project.copyWith(scenes: scenes));
    _toast('已复制 ${sorted.length} 个分镜');
  }

  void _deleteBeats(List<BeatRef> refs) {
    if (refs.isEmpty) return;
    final scenes = [
      for (final s in project.scenes) s.copyWith(beats: [...s.beats]),
    ];
    final sorted = [...refs]
      ..sort((a, b) {
        final s = b.scene.compareTo(a.scene);
        return s != 0 ? s : b.beat.compareTo(a.beat);
      });
    var deleted = 0;
    for (final ref in sorted) {
      if (ref.scene >= scenes.length) continue;
      final list = scenes[ref.scene].beats;
      if (list.length <= 1 || ref.beat >= list.length) continue;
      list.removeAt(ref.beat);
      deleted++;
    }
    if (deleted == 0) {
      _toast('每一幕至少需要保留一个分镜');
      return;
    }
    final nextScene = _scene.clamp(0, scenes.length - 1);
    final nextBeat = _beat.clamp(0, scenes[nextScene].beats.length - 1);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: nextScene,
      beatIndex: nextBeat,
      selected: -1,
    );
    _toast('已删除 $deleted 个分镜');
  }

  Future<void> _batchMarkBeats(List<BeatRef> refs) async {
    if (refs.isEmpty) return;
    final next = await showMarkerDialog(
      context,
      targetTitle: '已选 ${refs.length} 个分镜',
    );
    if (!mounted || next == null) return;
    final marker = next.clear
        ? const EditorMarker()
        : (next.marker ?? const EditorMarker());
    final scenes = [
      for (final s in project.scenes) s.copyWith(beats: [...s.beats]),
    ];
    var updated = 0;
    for (final ref in refs) {
      if (ref.scene < 0 || ref.scene >= scenes.length) continue;
      final list = scenes[ref.scene].beats;
      if (ref.beat < 0 || ref.beat >= list.length) continue;
      list[ref.beat] = list[ref.beat].copyWith(marker: marker);
      updated++;
    }
    if (updated == 0) return;
    _change(project.copyWith(scenes: scenes));
    _toast(next.clear ? '已清除 $updated 个分镜的标记' : '已标记 $updated 个分镜');
  }

  void _moveBeatsToScene(List<BeatRef> refs, int targetScene) {
    if (refs.isEmpty || targetScene < 0 || targetScene >= project.scenes.length) {
      return;
    }
    final scenes = [
      for (final s in project.scenes) s.copyWith(beats: [...s.beats]),
    ];
    final sorted = [...refs]
      ..sort((a, b) {
        final s = a.scene.compareTo(b.scene);
        return s != 0 ? s : a.beat.compareTo(b.beat);
      });
    // 按幕降序移除并保持移动分镜原有的相对顺序。
    final movable = <BeatRef>[];
    final remainingByScene = <int, int>{
      for (final (si, s) in scenes.indexed) si: s.beats.length,
    };
    for (final ref in sorted) {
      if (ref.scene == targetScene) continue;
      if (ref.scene < 0 || ref.scene >= scenes.length) continue;
      if (ref.beat < 0 || ref.beat >= scenes[ref.scene].beats.length) continue;
      if ((remainingByScene[ref.scene] ?? 0) <= 1) continue;
      remainingByScene[ref.scene] = remainingByScene[ref.scene]! - 1;
      movable.add(ref);
    }
    if (movable.isEmpty) {
      _toast('目标幕相同，或源幕仅剩一个分镜无法移出');
      return;
    }
    final extracted = [
      for (final ref in movable) scenes[ref.scene].beats[ref.beat],
    ];
    final descending = [...movable]
      ..sort((a, b) {
        final s = b.scene.compareTo(a.scene);
        return s != 0 ? s : b.beat.compareTo(a.beat);
      });
    for (final ref in descending) {
      scenes[ref.scene].beats.removeAt(ref.beat);
    }
    final dstBeats = scenes[targetScene].beats;
    final firstInserted = dstBeats.length;
    dstBeats.addAll(extracted);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: targetScene,
      beatIndex: firstInserted,
      selected: -1,
    );
    _toast('已移动 ${extracted.length} 个分镜至「${scenes[targetScene].title}」');
  }

  void _previewFromBeat(int si, int bi) {
    _navigateTo(si, bi, commandIndex: -1);
    unawaited(_preview(EditorPreviewRange.fromBeat));
  }

  Future<void> _markScene(int si) async {
    if (si < 0 || si >= project.scenes.length) return;
    final target = project.scenes[si];
    final next = await showMarkerDialog(
      context,
      targetTitle: target.title,
      initial: target.marker,
    );
    if (!mounted || next == null) return;
    final marker = next.clear
        ? const EditorMarker()
        : (next.marker ?? const EditorMarker());
    _change(_withScene(target.copyWith(marker: marker), si));
  }

  Future<void> _markBeat(int si, int bi) async {
    if (si < 0 ||
        si >= project.scenes.length ||
        bi < 0 ||
        bi >= project.scenes[si].beats.length) {
      return;
    }
    final target = project.scenes[si].beats[bi];
    final next = await showMarkerDialog(
      context,
      targetTitle: target.title,
      initial: target.marker,
    );
    if (!mounted || next == null) return;
    final marker = next.clear
        ? const EditorMarker()
        : (next.marker ?? const EditorMarker());
    _change(
      _withBeat(
        target.copyWith(marker: marker),
        sceneIndex: si,
        beatIndex: bi,
      ),
    );
  }

  void _editScriptRow(ScriptRowRef row, {String? speaker, String? text}) {
    if (row.sceneIndex >= project.scenes.length) return;
    final s = project.scenes[row.sceneIndex];
    if (row.beatIndex >= s.beats.length) return;
    final b = s.beats[row.beatIndex];
    if (row.commandIndex >= b.commands.length) return;
    final cmd = b.commands[row.commandIndex];
    final currentSpeaker = cmd.tag == 'dialogue' ? cmd.value('name') : '';
    final currentText = cmd.value('text');
    final speakerChanged =
        cmd.tag == 'dialogue' && speaker != null && speaker != currentSpeaker;
    final textChanged = text != null && text != currentText;
    if (!speakerChanged && !textChanged) return;
    final nextCmd = cmd.withArgs({
      if (speakerChanged) 'name': speaker,
      if (textChanged) 'text': text,
    });
    final nextCommands = [...b.commands]..[row.commandIndex] = nextCmd;
    final fieldLabel = speakerChanged && textChanged
        ? '说话人与台词'
        : speakerChanged
        ? '说话人'
        : '台词';
    _scriptState.lastUndoHint = '已更新「${b.title}」第 ${row.commandIndex + 1} 条$fieldLabel（已记入撤销）';
    _change(
      _withBeat(
        b.copyWith(commands: nextCommands),
        sceneIndex: row.sceneIndex,
        beatIndex: row.beatIndex,
      ),
      typing: 'script:${row.sceneIndex}:${row.beatIndex}:${row.commandIndex}',
    );
  }

  void _batchReplaceScriptSpeaker(List<ScriptRowRef> rows, String speaker) {
    if (rows.isEmpty) return;
    final scenes = [
      for (final s in project.scenes)
        s.copyWith(
          beats: [
            for (final b in s.beats) b.copyWith(commands: [...b.commands]),
          ],
        ),
    ];

    var changed = 0;
    for (final row in rows) {
      if (!row.isDialogue) continue;
      if (row.sceneIndex >= scenes.length) continue;
      final b = scenes[row.sceneIndex].beats[row.beatIndex];
      if (row.commandIndex >= b.commands.length) continue;
      final current = b.commands[row.commandIndex];
      if (current.value('name') == speaker) continue;
      b.commands[row.commandIndex] = current.withArgs({'name': speaker});
      changed++;
    }
    if (changed == 0) {
      _toast('所选行中没有需要修改说话人的对白');
      return;
    }
    _scriptState.lastUndoHint = '已批量替换 $changed 条对白的说话人（已合并为单步撤销）';
    _change(project.copyWith(scenes: scenes));
    _toast('已批量替换 $changed 条对白的说话人');
  }

  void _replaceScriptMatch(ScriptReplaceMatch match, String replacement) {
    final next = applyScriptReplaceMatch(project, match, replacement);
    if (identical(next, project)) return;
    final fieldLabel = match.inSpeaker ? '说话人' : '台词';
    _scriptState.lastUndoHint = '已替换 1 处$fieldLabel（可撤销）';
    _change(next);
  }

  void _replaceAllScriptMatches(
    String query,
    String replacement,
    ScriptReplaceScope scope,
    ScriptReplaceField field,
    bool caseSensitive,
  ) {
    final result = applyScriptReplaceAll(
      project,
      query,
      replacement,
      scope: scope,
      field: field,
      sceneIndex: _scene,
      caseSensitive: caseSensitive,
    );
    if (result.replacedCount == 0 || identical(result.project, project)) {
      _toast('没有可替换的匹配项');
      return;
    }
    _scriptState.lastUndoHint =
        '已批量替换 ${result.replacedCount} 处（涉及 ${result.affectedRows} 行，已合并为单步撤销）';
    _change(result.project);
    _toast('已批量替换 ${result.replacedCount} 处');
  }

  void _insertDialogueAfterRow(ScriptRowRef row) {
    if (row.sceneIndex < 0 || row.sceneIndex >= project.scenes.length) return;
    final targetScene = project.scenes[row.sceneIndex];
    if (row.beatIndex < 0 || row.beatIndex >= targetScene.beats.length) return;
    final targetBeat = targetScene.beats[row.beatIndex];
    final insertAt = (row.commandIndex + 1).clamp(0, targetBeat.commands.length);
    final speaker = row.isDialogue ? row.speaker.trim() : '';
    final nextCommands = [...targetBeat.commands]
      ..insert(
        insertAt,
        EditCommand('dialogue', {if (speaker.isNotEmpty) 'name': speaker}),
      );
    _change(
      _withBeat(
        targetBeat.copyWith(commands: nextCommands),
        sceneIndex: row.sceneIndex,
        beatIndex: row.beatIndex,
      ),
      sceneIndex: row.sceneIndex,
      beatIndex: row.beatIndex,
      selected: insertAt,
    );
  }

  void _duplicateScriptRow(ScriptRowRef row) {
    if (row.sceneIndex < 0 || row.sceneIndex >= project.scenes.length) return;
    final targetScene = project.scenes[row.sceneIndex];
    if (row.beatIndex < 0 || row.beatIndex >= targetScene.beats.length) return;
    final targetBeat = targetScene.beats[row.beatIndex];
    if (row.commandIndex < 0 || row.commandIndex >= targetBeat.commands.length) {
      return;
    }
    final nextCommands = [...targetBeat.commands]
      ..insert(row.commandIndex + 1, targetBeat.commands[row.commandIndex]);
    _change(
      _withBeat(
        targetBeat.copyWith(commands: nextCommands),
        sceneIndex: row.sceneIndex,
        beatIndex: row.beatIndex,
      ),
      sceneIndex: row.sceneIndex,
      beatIndex: row.beatIndex,
      selected: row.commandIndex + 1,
    );
    _toast('已创建台词副本');
  }

  void _deleteScriptRows(List<ScriptRowRef> rows) {
    if (rows.isEmpty) return;
    final scenes = [
      for (final s in project.scenes)
        s.copyWith(
          beats: [
            for (final b in s.beats) b.copyWith(commands: [...b.commands]),
          ],
        ),
    ];
    final sorted = [...rows]
      ..sort((a, b) {
        final s = b.sceneIndex.compareTo(a.sceneIndex);
        if (s != 0) return s;
        final beatCmp = b.beatIndex.compareTo(a.beatIndex);
        if (beatCmp != 0) return beatCmp;
        return b.commandIndex.compareTo(a.commandIndex);
      });
    var deleted = 0;
    for (final row in sorted) {
      if (row.sceneIndex < 0 || row.sceneIndex >= scenes.length) continue;
      final beats = scenes[row.sceneIndex].beats;
      if (row.beatIndex < 0 || row.beatIndex >= beats.length) continue;
      final cmds = beats[row.beatIndex].commands;
      if (row.commandIndex < 0 || row.commandIndex >= cmds.length) continue;
      cmds.removeAt(row.commandIndex);
      deleted++;
    }
    if (deleted == 0) return;
    final curCmds = scenes[_scene].beats[_beat].commands;
    final nextSelected = _command < 0 || curCmds.isEmpty
        ? -1
        : _command.clamp(0, curCmds.length - 1);
    _change(project.copyWith(scenes: scenes), selected: nextSelected);
    _toast('已删除 $deleted 条台词');
  }

  void _appendDialogue(int sceneIndex) {
    if (sceneIndex < 0 || sceneIndex >= project.scenes.length) return;

    final scene = project.scenes[sceneIndex];
    final speaker =
        scene.beats
            .expand((beat) => beat.commands)
            .where((command) => command.tag == 'dialogue')
            .map((command) => command.value('name'))
            .where((name) => name.isNotEmpty)
            .lastOrNull ??
        '';
    final beats = [
      ...scene.beats,
      StoryBeat('新对白', [
        EditCommand('dialogue', {if (speaker.isNotEmpty) 'name': speaker}),
      ]),
    ];
    final scenes = [...project.scenes]
      ..[sceneIndex] = scene.copyWith(beats: beats);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: sceneIndex,
      beatIndex: beats.length - 1,
      selected: 0,
    );
    setState(() => _workspace = _EditorWorkspace.script);
  }

  void _appendDialogueGroups(
    int sceneIndex,
    int beatIndex,
    List<ScriptPasteBeatGroup> groups,
    ScriptPasteSplitMode mode,
  ) {
    if (sceneIndex < 0 || sceneIndex >= project.scenes.length) return;
    final nonEmptyGroups = groups.where((g) => g.lines.isNotEmpty).toList();
    if (nonEmptyGroups.isEmpty) return;
    final targetScene = project.scenes[sceneIndex];
    final beats = [...targetScene.beats];
    var totalLines = 0;
    final importedBeats = <int>{};
    var focusBeat = 0;
    var focusCommand = 0;

    if (mode == ScriptPasteSplitMode.currentBeat &&
        beatIndex >= 0 &&
        beatIndex < beats.length) {
      final targetBeat = beats[beatIndex];
      final commands = [...targetBeat.commands];
      focusBeat = beatIndex;
      focusCommand = commands.length;
      for (final group in nonEmptyGroups) {
        for (final line in group.lines) {
          commands.add(
            EditCommand('dialogue', {
              if (line.resolvedSpeaker.isNotEmpty) 'name': line.resolvedSpeaker,
              if (line.text.isNotEmpty) 'text': line.text,
            }),
          );
          totalLines++;
        }
      }
      beats[beatIndex] = targetBeat.copyWith(commands: commands);
      importedBeats.add(beatIndex);
      _scriptState.setImportedBeats(
        sceneIndex,
        importedBeats,
        '已追加 $totalLines 条对白至「${targetBeat.title}」',
      );
    } else {
      focusBeat = beats.length;
      focusCommand = 0;
      for (final (gi, group) in nonEmptyGroups.indexed) {
        final commands = [
          for (final line in group.lines)
            EditCommand('dialogue', {
              if (line.resolvedSpeaker.isNotEmpty) 'name': line.resolvedSpeaker,
              if (line.text.isNotEmpty) 'text': line.text,
            }),
        ];
        totalLines += commands.length;
        importedBeats.add(beats.length);
        final beatTitle = group.title?.trim().isNotEmpty == true
            ? group.title!.trim()
            : '导入分镜 ${gi + 1}';
        beats.add(StoryBeat(beatTitle, commands));
      }
      _scriptState.setImportedBeats(
        sceneIndex,
        importedBeats,
        '已导入 $totalLines 条对白（新建 ${nonEmptyGroups.length} 个分镜）',
      );
    }

    _scriptState.lastUndoHint = '已导入 $totalLines 条对白（已合并为单步撤销）';
    final scenes = [...project.scenes]
      ..[sceneIndex] = targetScene.copyWith(beats: beats);
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: sceneIndex,
      beatIndex: focusBeat,
      selected: focusCommand,
    );
    setState(() => _workspace = _EditorWorkspace.script);
  }
}

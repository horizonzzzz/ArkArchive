// ignore_for_file: invalid_use_of_protected_member
part of '../story_editor_page.dart';

/// 作品常用素材的保留条数，超出后淘汰最久未使用的项。
const _recentMaterialLimit = 12;

extension _StoryEditorPageNavigation on _StoryEditorPageState {
  /// 把本次用到的素材记入作品常用素材，和主编辑动作合成同一次撤销事务。
  EditorProject _withRecentMaterials(
    EditorProject next,
    List<EditCommand> commands,
  ) {
    var recent = next.recentMaterials;
    for (final command in commands) {
      for (final field
          in editorFields[command.tag]?.$2 ?? const <EditorField>[]) {
        if (!field.isAsset) continue;
        final key = command.value(field.key).trim();
        if (key.isEmpty || key == 'char_empty') continue;
        recent = [
          key,
          ...recent.where((item) => item != key),
        ].take(_recentMaterialLimit).toList();
      }
    }
    return identical(recent, next.recentMaterials)
        ? next
        : next.copyWith(recentMaterials: recent);
  }

  /// 记录导航历史并跳转到指定位置（P1-4：Alt+←/→ 前进后退）。
  void _navigateTo(
    int sceneIndex,
    int beatIndex, {
    int commandIndex = -1,
    bool recordHistory = true,
    _EditorWorkspace? workspace,
  }) {
    _commitPendingEdits();
    if (sceneIndex < 0 || sceneIndex >= project.scenes.length) return;
    final targetBeats = project.scenes[sceneIndex].beats;
    if (beatIndex < 0 || beatIndex >= targetBeats.length) return;
    final targetCmds = targetBeats[beatIndex].commands;
    final clampedCmd = commandIndex < 0 || targetCmds.isEmpty
        ? -1
        : commandIndex.clamp(0, targetCmds.length - 1);
    final current = EditorPosition(
      scene: _scene,
      beat: _beat,
      command: _command,
    );
    final nextPos = EditorPosition(
      scene: sceneIndex,
      beat: beatIndex,
      command: clampedCmd,
    );
    if (recordHistory &&
        (current.scene != nextPos.scene ||
            current.beat != nextPos.beat ||
            current.command != nextPos.command)) {
      _navBack.add(current);
      if (_navBack.length > 50) _navBack.removeAt(0);
      _navForward.clear();
    }
    setState(() {
      _scene = sceneIndex;
      _beat = beatIndex;
      _command = clampedCmd;
      _selectedCommands
        ..clear()
        ..addAll(clampedCmd >= 0 ? [clampedCmd] : const []);
      _selectionAnchor = clampedCmd >= 0 ? clampedCmd : null;
      _multiSelect = false;
      _mobileInspectorOpen = false;
      _playing = false;
      _timelineSource = null;
      _typing = null;
      _formVersion++;
      if (workspace != null) _workspace = workspace;
    });
    final currentProject = project;
    _positions[currentProject.id] = nextPos;
    _pendingPosition = (currentProject.id, currentProject.updatedAt, nextPos);
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 450), _flush);
  }

  void _stepNavHistory(int delta) {
    if (delta < 0) {
      if (_navBack.isEmpty) return;
      final current = EditorPosition(
        scene: _scene,
        beat: _beat,
        command: _command,
      );
      final target = _navBack.removeLast();
      _navForward.add(current);
      _navigateTo(
        target.scene.clamp(0, project.scenes.length - 1),
        target.beat.clamp(
          0,
          project
                  .scenes[target.scene.clamp(0, project.scenes.length - 1)]
                  .beats
                  .length -
              1,
        ),
        commandIndex: target.command,
        recordHistory: false,
      );
    } else {
      if (_navForward.isEmpty) return;
      final current = EditorPosition(
        scene: _scene,
        beat: _beat,
        command: _command,
      );
      final target = _navForward.removeLast();
      _navBack.add(current);
      _navigateTo(
        target.scene.clamp(0, project.scenes.length - 1),
        target.beat.clamp(
          0,
          project
                  .scenes[target.scene.clamp(0, project.scenes.length - 1)]
                  .beats
                  .length -
              1,
        ),
        commandIndex: target.command,
        recordHistory: false,
      );
    }
  }

  /// 校验「前往」：切到问题所在分镜并选中问题指令（P0-6 校验定位）。
  void _gotoIssue(EditorIssue issue) {
    if (!issue.locatable ||
        issue.sceneIndex >= project.scenes.length ||
        issue.beatIndex >= project.scenes[issue.sceneIndex].beats.length) {
      return;
    }
    _navigateTo(
      issue.sceneIndex,
      issue.beatIndex,
      commandIndex: issue.commandIndex,
      workspace: _EditorWorkspace.stage,
    );
  }

  EditorProject _withScene(EditorScene next, [int? sceneIndex]) => project
      .copyWith(scenes: [...project.scenes]..[sceneIndex ?? _scene] = next);

  EditorProject _withBeat(StoryBeat next, {int? sceneIndex, int? beatIndex}) {
    final si = sceneIndex ?? _scene;
    final bi = beatIndex ?? _beat;
    final targetScene = project.scenes[si];
    return _withScene(
      targetScene.copyWith(beats: [...targetScene.beats]..[bi] = next),
      si,
    );
  }

  void _seekTimeline(TrackAddress cursor, {TrackAddress? source}) {
    _navigateTo(cursor.scene, cursor.beat, commandIndex: cursor.command);
    setState(() {
      _timelineSource = source;
      if (source != null && _timelinePanelCollapsed) {
        _timelinePanelCollapsed = false;
        unawaited(_saveLayoutSettings());
      }
    });
  }

  void _openTimelineAddress(TrackAddress address) => _navigateTo(
    address.scene,
    address.beat,
    commandIndex: address.command,
    workspace: _EditorWorkspace.stage,
  );

  StoryBeat _timelineBeat(TrackAddress address) =>
      project.scenes[address.scene].beats[address.beat];

  void _insertTimelineCommands(
    TrackAddress address,
    List<EditCommand> commands, [
    EditorAsset? asset,
  ]) {
    if (commands.isEmpty) return;
    final target = _timelineBeat(address);
    final list = [...target.commands]..insertAll(address.command, commands);
    var next = _withBeat(
      target.copyWith(commands: list),
      sceneIndex: address.scene,
      beatIndex: address.beat,
    );
    if (asset != null) {
      next = next.copyWith(assets: {...next.assets, asset.key: asset});
    }
    next = _withRecentMaterials(next, commands);
    _change(
      next,
      sceneIndex: address.scene,
      beatIndex: address.beat,
      selected: address.command + commands.length - 1,
    );
  }

  void _applyTimelineResize(TimelineResizePlan plan) {
    final targetSceneIndex = plan.span.initial.source.scene == _scene
        ? _scene
        : (plan.insertAddress?.scene ?? plan.removeAddress?.scene ?? _scene);
    final scene = project.scenes[targetSceneIndex];
    final changed = <int, List<EditCommand>>{};
    List<EditCommand> at(int beat) =>
        changed.putIfAbsent(beat, () => [...scene.beats[beat].commands]);

    // 先按原坐标剥离同段内带素材的差分再入场，保留其余字段及全局聚焦。
    for (final reentry in plan.stripNameReentries) {
      if (reentry.scene != targetSceneIndex) continue;
      final commands = at(reentry.beat);
      if (reentry.command >= 0 && reentry.command < commands.length) {
        commands[reentry.command] = commands[reentry.command].withArgs({
          'name': '',
        });
      }
    }

    final remove = plan.removeAddress;
    final insert = plan.insertAddress;
    final insertCmd = plan.insertCommand;

    if (remove != null && remove.scene == targetSceneIndex) {
      final commands = at(remove.beat);
      if (remove.command >= 0 && remove.command < commands.length) {
        commands.removeAt(remove.command);
      }
    }

    int? actualInsertIndex;
    if (insert != null &&
        insertCmd != null &&
        insert.scene == targetSceneIndex) {
      final commands = at(insert.beat);
      var index = insert.command;
      if (remove != null &&
          remove.scene == targetSceneIndex &&
          insert.beat == remove.beat &&
          insert.command > remove.command) {
        index -= 1;
      }
      index = index.clamp(0, commands.length);
      commands.insert(index, insertCmd);
      actualInsertIndex = index;
    }

    final scenes = [...project.scenes];
    scenes[targetSceneIndex] = scene.copyWith(
      beats: [
        for (final (index, beat) in scene.beats.indexed)
          changed[index] == null
              ? beat
              : beat.copyWith(commands: changed[index]),
      ],
    );

    final nextScene = scenes[targetSceneIndex];
    var nextBeat = _beat.clamp(0, nextScene.beats.length - 1);
    var nextCommand = _command;
    if (plan.edge == TimelineResizeEdge.start &&
        plan.nextSelectedSource.scene == targetSceneIndex) {
      nextBeat = plan.nextSelectedSource.beat;
      nextCommand = plan.nextSelectedSource.command;
    } else if (nextCommand >= 0) {
      if (remove != null &&
          remove.scene == targetSceneIndex &&
          remove.beat == nextBeat &&
          remove.command < nextCommand) {
        nextCommand -= 1;
      }
      if (insert != null &&
          actualInsertIndex != null &&
          insert.scene == targetSceneIndex &&
          insert.beat == nextBeat &&
          actualInsertIndex <= nextCommand) {
        nextCommand += 1;
      }
      final beatCommands = nextScene.beats[nextBeat].commands;
      nextCommand = beatCommands.isEmpty
          ? -1
          : nextCommand.clamp(0, beatCommands.length - 1);
    }

    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: targetSceneIndex,
      beatIndex: nextBeat,
      selected: nextCommand,
      timelineSource: plan.nextSelectedSource,
    );
  }

  void _editTimelineSource(
    TrackAddress address,
    EditCommand updated, {
    String? typing,
    EditorAsset? asset,
  }) {
    final target = _timelineBeat(address);
    final list = [...target.commands]..[address.command] = updated;
    var next = _withBeat(
      target.copyWith(commands: list),
      sceneIndex: address.scene,
      beatIndex: address.beat,
    );
    if (asset != null) {
      next = next.copyWith(assets: {...next.assets, asset.key: asset});
    }
    next = _withRecentMaterials(next, [updated]);
    _change(next, typing: typing, timelineSource: address);
  }

  void _replaceTimelineMedia(
    TrackAddress address,
    String field,
    TimelineMaterial material,
  ) {
    final current = _timelineBeat(address).commands[address.command];
    if (current.raw != null) return;
    _editTimelineSource(
      address,
      current.withArgs({field: material.key}),
      asset: material.asset,
    );
  }

  void _deleteTimelineCommand(TrackAddress address) {
    if (address.scene < 0 || address.scene >= project.scenes.length) return;
    final targetScene = project.scenes[address.scene];
    if (address.beat < 0 || address.beat >= targetScene.beats.length) return;
    final targetBeat = targetScene.beats[address.beat];
    if (address.command < 0 || address.command >= targetBeat.commands.length) {
      return;
    }
    final nextCommands = [...targetBeat.commands]..removeAt(address.command);
    final nextSelected = nextCommands.isEmpty
        ? -1
        : math.min(address.command, nextCommands.length - 1);
    _change(
      _withBeat(
        targetBeat.copyWith(commands: nextCommands),
        sceneIndex: address.scene,
        beatIndex: address.beat,
      ),
      sceneIndex: address.scene,
      beatIndex: address.beat,
      selected: nextSelected,
      timelineSource: null,
    );
    _toast('已删除该轨道指令');
  }

  Future<void> _pickReplaceTimelineMedia(
    TrackAddress address,
    String field,
    FieldType type,
  ) async {
    final original = project;
    final current = _timelineBeat(address).commands[address.command];
    if (current.raw != null) return;
    final result = await showAkDialog<(String, EditorAsset?)>(
      context: context,
      builder: (_) => EditorMaterialPicker(
        field: EditorField(field, '替换素材', type),
        current: current.value(field),
        resources: _resources,
        assets: original.assets,
        embeddedBytes: original.embeddedPrtsBytes,
        storage: widget.storage,
      ),
    );
    if (!mounted || !identical(original, project) || result == null) return;
    if (result.$1.isEmpty) return;
    _replaceTimelineMedia(
      address,
      field,
      TimelineMaterial(type, result.$1, result.$2),
    );
  }

  Future<void> _pickInsertTimelineMedia(
    TrackSlot slot,
    TrackAddress insertAt,
  ) async {
    final type = slot.kind.media;
    if (type == null) return;
    final original = project;
    final result = await showAkDialog<(String, EditorAsset?)>(
      context: context,
      builder: (_) => EditorMaterialPicker(
        field: EditorField('material', trackSlotLabel(slot), type),
        current: '',
        resources: _resources,
        assets: original.assets,
        embeddedBytes: original.embeddedPrtsBytes,
        storage: widget.storage,
      ),
    );
    if (!mounted ||
        !identical(original, project) ||
        result == null ||
        result.$1.isEmpty) {
      return;
    }
    final command = trackMaterialCommand(slot, result.$1);
    if (command == null) return;
    _insertTimelineCommands(insertAt, [command], result.$2);
  }

  void _insertMaterialFromBox(
    EditorTimeline timeline,
    int playhead,
    TimelineMaterial material, {
    String? characterSlot,
  }) {
    final TrackSlot? slot = switch (material.type) {
      FieldType.background => (kind: TrackKind.background, id: ''),
      FieldType.cg => (kind: TrackKind.cg, id: ''),
      FieldType.character => (
        kind: TrackKind.character,
        id: characterSlot ?? 'm',
      ),
      FieldType.music => (kind: TrackKind.music, id: ''),
      _ => null,
    };
    if (slot == null) return;
    if (timeline.spanAt(slot, playhead) != null) {
      _toast('${trackSlotLabel(slot)}当前位置已有片段，可改用右键「替换当前选中片段素材」');
      return;
    }
    final command = trackMaterialCommand(slot, material.key);
    if (command == null) return;
    _insertTimelineCommands(timeline.insertAfter(playhead), [
      command,
    ], material.asset);
  }

  (TrackAddress, String)? _replaceableSelectedMedia(
    EditorTimeline timeline,
    int playhead,
    FieldType type,
  ) {
    final source = _timelineSource;
    if (source == null) return null;
    final span = timeline.spanForSource(playhead, source);
    if (span == null || span.slot.kind.media != type) return null;
    final origin = span.initial.mediaOrigin;
    if (origin == null) return null;
    final cmd = project
        .scenes[origin.$1.scene]
        .beats[origin.$1.beat]
        .commands[origin.$1.command];
    if (cmd.raw != null) return null;
    return origin;
  }

  bool _timelineMissing(TrackValue value, TrackKind kind) {
    final key = value.label;
    if (!key.startsWith('local_')) {
      final type =
          kind.media ??
          switch (kind) {
            TrackKind.sound => FieldType.sound,
            TrackKind.effect => FieldType.fx,
            _ => null,
          };
      return type != null && _resources.mediaUnavailable(type, key);
    }
    final asset = project.assets[key];
    return asset == null ||
        asset.isImage != (kind != TrackKind.music && kind != TrackKind.sound);
  }

  Widget _buildTimelineInspector(
    TrackAddress address, {
    bool includeContextHeader = true,
  }) {
    final target = _timelineBeat(address);
    final current = target.commands[address.command];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (includeContextHeader) ...[
          Text('修改来源会影响整段', style: Theme.of(context).textTheme.labelMedium),
          Text('${project.scenes[address.scene].title} / ${target.title}'),
        ],
        EditorInspector(
          materialIndex: _resources.materialIndex,
          mediaCatalog: _mediaCatalog,
          key: ValueKey(address),
          project: project,
          commands: target.commands,
          activeIndex: address.command,
          selectedIndices: {address.command},
          formVersion: _formVersion,
          issues: _issuesFor(address.scene, address.beat, address.command),
          frequentSpeakers: collectFrequentSpeakers(project),
          onUpdateCommand: (values, {String? typing}) => _editTimelineSource(
            address,
            current.withArgs(values),
            typing: typing,
          ),
          onUpdateMany: (_, values) =>
              _editTimelineSource(address, current.withArgs(values)),
          onReplaceSource: (updated) =>
              _editTimelineSource(address, updated, typing: 'source'),
          onPickMedia: (field) async {
            final original = project;
            final result = await showAkDialog<(String, EditorAsset?)>(
              context: context,
              builder: (_) => EditorMaterialPicker(
                field: field,
                current: current.value(field.key),
                resources: _resources,
                assets: original.assets,
                embeddedBytes: original.embeddedPrtsBytes,
                storage: widget.storage,
              ),
            );
            if (!mounted ||
                !identical(original, project) ||
                _timelineSource != address ||
                result == null) {
              return;
            }
            _replaceTimelineMedia(
              address,
              field.key,
              TimelineMaterial(field.type, result.$1, result.$2),
            );
          },
          onDropMedia: (field, material) =>
              _replaceTimelineMedia(address, field.key, material),
          onFocusTypingEnd: (fieldKey) {
            if (_typing == fieldKey) _typing = null;
          },
          allowDialogueContinuation: false,
          expandAdvancedByDefault: widget.settings.editorExpandAdvanced,
          onContinueDialogue: _continueDialogue,
          onResetCommand: () {
            final definition = editorFields[current.tag];
            if (current.raw != null || definition == null) return;
            _editTimelineSource(
              address,
              EditCommand(current.tag, {
                for (final field in definition.$2)
                  if (field.initial.isNotEmpty) field.key: field.initial,
              }),
            );
            AkToast.show(
              context,
              '已重置参数',
              tone: AkToastTone.info,
              actionLabel: '撤销',
              onAction: () => _history(redo: false),
            );
          },
        ),
      ],
    );
  }

  Widget _timelineInheritance() {
    final inherited = resolveInheritedStageObjects(project, _scene, _beat);
    if (inherited.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 36,
      child: AkHorizontalScroll(
        builder: (_, controller) => ListView(
          controller: controller,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          children: [
            for (final item in inherited)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Center(
                  child: AkChip(
                    tooltip: '跳到继承来源：${item.value.label}',
                    label: '入镜继承 · ${trackSlotLabel(item.slot)}',
                    onTap: () => _openTimelineAddress(item.value.source),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

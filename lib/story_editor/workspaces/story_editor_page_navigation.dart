// ignore_for_file: invalid_use_of_protected_member
part of '../story_editor_page.dart';

extension _StoryEditorPageNavigation on _StoryEditorPageState {
  /// 记录导航历史并跳转到指定位置（P1-4：Alt+←/→ 前进后退）。
  void _navigateTo(
    int sceneIndex,
    int beatIndex, {
    int commandIndex = -1,
    bool recordHistory = true,
    _EditorWorkspace? workspace,
  }) {
    _scriptKey.currentState?.commitPendingEdits();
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
    _change(
      next,
      sceneIndex: address.scene,
      beatIndex: address.beat,
      selected: address.command + commands.length - 1,
    );
  }

  void _trimTimeline(
    TrackAddress address,
    EditCommand clear,
    List<TrackAddress> reentries,
  ) {
    final scene = project.scenes[address.scene];
    final changed = <int, List<EditCommand>>{};
    List<EditCommand> at(int beat) =>
        changed.putIfAbsent(beat, () => [...scene.beats[beat].commands]);
    // 同段内带素材的差分指令会重新上场。去掉素材，保留其余字段及全局聚焦。
    for (final reentry in reentries) {
      final commands = at(reentry.beat);
      commands[reentry.command] = commands[reentry.command].withArgs({
        'name': '',
      });
    }
    at(address.beat).insert(address.command, clear);
    final scenes = [...project.scenes];
    scenes[address.scene] = scene.copyWith(
      beats: [
        for (final (index, beat) in scene.beats.indexed)
          changed[index] == null
              ? beat
              : beat.copyWith(commands: changed[index]),
      ],
    );
    _change(
      project.copyWith(scenes: scenes),
      sceneIndex: address.scene,
      beatIndex: address.beat,
      selected: address.command,
    );
    setState(() => _timelineSource = address);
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
          key: ValueKey(address),
          project: project,
          commands: target.commands,
          activeIndex: address.command,
          selectedIndices: {address.command},
          formVersion: _formVersion,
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
          },
        ),
      ],
    );
  }

  Widget _timelineInheritance() {
    final state = EditorTimeline.of(project, _scene).stateBeforeBeat(_beat);
    if (state.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (final entry in state.entries)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: Center(
                child: AkChip(
                  tooltip: '跳到继承来源：${entry.value.label}',
                  label: '入镜继承 · ${trackSlotLabel(entry.key)}',
                  onTap: () => _openTimelineAddress(entry.value.source),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

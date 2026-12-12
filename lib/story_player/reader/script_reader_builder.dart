import '../data/media_catalog.dart';
import '../runtime/story_engine.dart';
import '../script.dart';
import 'script_reader_document.dart';

/// 将原始 [StoryScript] 静态结构化为纵向阅读文档。
///
/// 解析为纯计算、单遍扫描，不触发网络或音频；每个可跳转块均保留精确的
/// `commandIndex` 与所在分支的 `choiceOverrides`，以支持点击任意一句无缝切回剧场。
class ScriptReaderBuilder {
  ScriptReaderBuilder({
    required this.script,
    required this.catalog,
    this.title = '',
    this.doctorName = '博士',
  });

  final StoryScript script;
  final MediaCatalog catalog;
  final String title;
  final String doctorName;

  int _ordinal = 0;
  final List<ScriptLocationBlock> _locations = [];

  ScriptReaderDocument build() {
    var resolvedTitle = title;
    var isVideoOnly = false;
    for (final c in script.commands) {
      if (c.tag != 'header') continue;
      if (resolvedTitle.isEmpty && c.text.isNotEmpty) resolvedTitle = c.text;
      isVideoOnly = c.flag('is_video_only');
      break;
    }

    final root = _BlockCollector();
    final frames = <_DecisionFrame>[];
    var pendingMultiline = _MultilineBuffer();
    String? overlayMergeSource;
    final activeStickers = <String>{};
    String? lastBg;
    var lastBlockerDark = false;
    var hasWarpOrLabel = false;
    for (final c in script.commands) {
      if (c.tag == 'warp' || c.tag == 'label') {
        hasWarpOrLabel = true;
        break;
      }
    }

    _BlockCollector currentTarget() =>
        frames.isEmpty ? root : frames.last.currentTarget();

    Map<int, String> currentChoiceOverrides() {
      if (frames.isEmpty) return const {};
      final overrides = <int, String>{};
      for (final frame in frames) {
        final value = frame.activeRepresentativeValue;
        if (value != null && value.isNotEmpty) {
          overrides[frame.commandIndex] = value;
        }
      }
      return overrides.isEmpty ? const {} : Map.unmodifiable(overrides);
    }

    void flushMultiline() {
      if (!pendingMultiline.hasContent) return;
      final speaker = _translate(pendingMultiline.speaker);
      final rawSpeaker = _translate(
        pendingMultiline.speaker,
        keepNickname: true,
      );
      final text = pendingMultiline.text;
      final rawText = pendingMultiline.rawText;
      final target = currentTarget();
      final grouped = target.canGroupSpeaker(speaker);
      final overrides = currentChoiceOverrides();
      target.add(
        ScriptLineBlock(
          commandIndex: pendingMultiline.commandIndex,
          line: pendingMultiline.line,
          kind: speaker.trim().isEmpty
              ? ScriptLineKind.narration
              : ScriptLineKind.dialogue,
          speaker: speaker,
          text: text,
          rawSpeaker: rawSpeaker,
          rawText: rawText,
          plainText: StoryEngine.plainText(text),
          ordinal: ++_ordinal,
          groupedWithPrevious: grouped,
          branchNote: target.branchNote,
          jumpTarget: ScriptJumpTarget(
            commandIndex: pendingMultiline.commandIndex,
            choiceOverrides: overrides,
          ),
        ),
      );
      pendingMultiline = _MultilineBuffer();
    }

    void closeFrame() {
      flushMultiline();
      overlayMergeSource = null;
      final frame = frames.removeLast();
      final block = frame.buildBlock();
      final orphanPreamble = frame.orphanPreamble;
      final target = currentTarget();
      target.add(block);
      // 决策后先播共通内容再立即汇合（无分支 bucket）时，按实际播放顺序接在决策块之后。
      for (final trailing in orphanPreamble) {
        target.add(trailing);
      }
    }

    void closeAllFrames() {
      while (frames.isNotEmpty) {
        closeFrame();
      }
    }

    for (var i = 0; i < script.commands.length; i++) {
      final c = script.commands[i];
      final tag = c.tag;

      // warp/label 可能导致非结构化跳转，遇之直接安全收口当前分支回退线性渲染。
      if (tag == 'warp' || tag == 'label') {
        closeAllFrames();
        continue;
      }

      if (tag == 'decision') {
        flushMultiline();
        overlayMergeSource = null;
        final rawOptions = c.value('options');
        if (rawOptions.isEmpty) continue;
        final rawParts = rawOptions.split(';');
        final rawValues = c
            .value('values')
            .split(';')
            .map((s) => s.trim())
            .toList();
        final options = <ScriptDecisionOption>[
          for (var idx = 0; idx < rawParts.length; idx++)
            ScriptDecisionOption(
              index: idx,
              label: _translate(
                rawParts[idx].startsWith('&')
                    ? rawParts[idx].substring(1)
                    : rawParts[idx],
              ),
              value: idx < rawValues.length && rawValues[idx].isNotEmpty
                  ? rawValues[idx]
                  : '${idx + 1}',
              disabled: rawParts[idx].startsWith('&'),
            ),
        ];
        final jump = ScriptJumpTarget(
          commandIndex: i,
          choiceOverrides: currentChoiceOverrides(),
        );
        // 若上一层决策还未遇到 predicate，或嵌套已达 2 层，或脚本含 warp/label，先收口。
        if (hasWarpOrLabel) {
          closeAllFrames();
          currentTarget().add(
            ScriptDecisionBlock(
              commandIndex: i,
              line: c.line,
              options: options,
              branches: const [],
              jumpTarget: jump,
            ),
          );
          continue;
        }
        if (frames.isNotEmpty &&
            (!frames.last.hasActiveBranch || frames.length >= 2)) {
          closeFrame();
        }
        frames.add(
          _DecisionFrame(
            commandIndex: i,
            line: c.line,
            options: options,
            jumpTarget: jump,
          ),
        );
        continue;
      }

      if (tag == 'predicate') {
        flushMultiline();
        overlayMergeSource = null;
        final rawRefs = c.value('references');
        final refs = rawRefs.isEmpty
            ? <String>[]
            : rawRefs
                  .split(';')
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();

        if (hasWarpOrLabel) {
          currentTarget().branchNote = refs.isEmpty
              ? null
              : '分支 ${refs.join(' / ')}';
          continue;
        }

        if (frames.isEmpty) continue;

        // 空 references 表示全部分支汇合；若包含当前决策所有选项值，也视为汇合。
        if (refs.isEmpty) {
          closeFrame();
          continue;
        }
        // 从栈顶向下匹配对应的 decision 帧，处理内层分支提前回归外层的情况。
        var handled = false;
        while (frames.isNotEmpty) {
          final top = frames.last;
          if (top.isConvergence(refs)) {
            closeFrame();
            handled = true;
            break;
          }
          if (top.matchesSubset(refs)) {
            top.activateRefs(refs);
            handled = true;
            break;
          }
          // 既不是汇合也不是当前决策子集：收口当前决策并继续向外层核对。
          closeFrame();
        }
        if (!handled) {
          // 无对应 decision 的孤立 predicate，忽略即可。
        }
        continue;
      }

      if (tag == 'multiline') {
        overlayMergeSource = null;
        final piece = _translate(c.text).replaceAll(r'\n', '\n');
        if (piece.isEmpty) {
          flushMultiline();
          continue;
        }
        final rawPiece = _translate(
          c.text,
          keepNickname: true,
        ).replaceAll(r'\n', '\n');
        if (!pendingMultiline.hasContent) {
          pendingMultiline
            ..commandIndex = i
            ..line = c.line
            ..speaker = c.value('name');
        }
        pendingMultiline
          ..text += piece
          ..rawText += rawPiece;
        if (c.flag('end')) {
          flushMultiline();
        }
        continue;
      }

      if (tag == 'dialogue' || tag == 'dialog' || tag == 'aside') {
        overlayMergeSource = null;
        if (c.text.isEmpty) {
          flushMultiline();
          continue;
        }
        flushMultiline();
        final rawName = tag == 'aside' ? '' : c.value('name');
        final speaker = _translate(rawName);
        final rawSpeaker = _translate(rawName, keepNickname: true);
        final text = _translate(c.text).replaceAll(r'\n', '\n');
        final rawText = _translate(
          c.text,
          keepNickname: true,
        ).replaceAll(r'\n', '\n');
        final target = currentTarget();
        final grouped = target.canGroupSpeaker(speaker);
        target.add(
          ScriptLineBlock(
            commandIndex: i,
            line: c.line,
            kind: speaker.trim().isEmpty
                ? ScriptLineKind.narration
                : ScriptLineKind.dialogue,
            speaker: speaker,
            text: text,
            rawSpeaker: rawSpeaker,
            rawText: rawText,
            plainText: StoryEngine.plainText(text),
            ordinal: ++_ordinal,
            groupedWithPrevious: grouped,
            branchNote: target.branchNote,
            jumpTarget: ScriptJumpTarget(
              commandIndex: i,
              choiceOverrides: currentChoiceOverrides(),
            ),
          ),
        );
        continue;
      }

      if (tag == 'endtip' && c.text.isNotEmpty) {
        flushMultiline();
        overlayMergeSource = null;
        final text = _translate(c.text).replaceAll(r'\n', '\n');
        final rawText = _translate(
          c.text,
          keepNickname: true,
        ).replaceAll(r'\n', '\n');
        currentTarget().add(
          ScriptLineBlock(
            commandIndex: i,
            line: c.line,
            kind: ScriptLineKind.endtip,
            speaker: '',
            text: text,
            rawSpeaker: '',
            rawText: rawText,
            plainText: StoryEngine.plainText(text),
            ordinal: ++_ordinal,
            branchNote: currentTarget().branchNote,
            jumpTarget: ScriptJumpTarget(
              commandIndex: i,
              choiceOverrides: currentChoiceOverrides(),
            ),
          ),
        );
        continue;
      }

      if (tag == 'stickerclear') {
        activeStickers.clear();
        continue;
      }

      if (tag == 'subtitle' || tag == 'sticker') {
        flushMultiline();
        final raw = c.value('text');
        final isMulti = c.flag('multi');
        final stickerId = tag == 'sticker' ? c.value('id') : '';
        final stickerAlreadyActive =
            stickerId.isNotEmpty && activeStickers.contains(stickerId);
        final canSeekDirectly = StoryEngine.canSeekOverlayCommand(
          c,
          stickerAlreadyActive: stickerAlreadyActive,
        );
        if (stickerId.isNotEmpty) {
          if (stickerAlreadyActive && !isMulti) {
            activeStickers.remove(stickerId);
          } else if (!stickerAlreadyActive && raw.trim().isNotEmpty) {
            final x = c.number('x'), y = c.number('y');
            if (x >= 0 && x <= 1280 && y >= 0 && y <= 720) {
              activeStickers.add(stickerId);
            }
          }
        }
        if (c.flag('hidelog') || raw.trim().isEmpty) {
          overlayMergeSource = null;
          continue;
        }
        final text = _translate(raw).replaceAll(r'\n', '\n');
        final rawText = _translate(
          raw,
          keepNickname: true,
        ).replaceAll(r'\n', '\n');
        final target = currentTarget();

        if (isMulti &&
            overlayMergeSource == tag &&
            target.blocks.isNotEmpty &&
            target.blocks.last is ScriptLineBlock) {
          final prev = target.blocks.last as ScriptLineBlock;
          final mergedText = prev.text + text;
          final mergedRaw = prev.rawText + rawText;
          target.blocks[target.blocks.length - 1] = ScriptLineBlock(
            commandIndex: prev.commandIndex,
            line: prev.line,
            kind: prev.kind,
            speaker: '',
            text: mergedText,
            rawSpeaker: '',
            rawText: mergedRaw,
            plainText: StoryEngine.plainText(mergedText),
            ordinal: prev.ordinal,
            branchNote: prev.branchNote,
            jumpTarget: prev.jumpTarget,
          );
        } else {
          target.add(
            ScriptLineBlock(
              commandIndex: i,
              line: c.line,
              kind: tag == 'subtitle'
                  ? ScriptLineKind.subtitle
                  : ScriptLineKind.sticker,
              speaker: '',
              text: text,
              rawSpeaker: '',
              rawText: rawText,
              plainText: StoryEngine.plainText(text),
              ordinal: ++_ordinal,
              branchNote: target.branchNote,
              jumpTarget: canSeekDirectly
                  ? ScriptJumpTarget(
                      commandIndex: i,
                      choiceOverrides: currentChoiceOverrides(),
                    )
                  : null,
            ),
          );
        }
        overlayMergeSource = tag;
        continue;
      }

      if (tag == 'animtext' && c.value('name') == 'group_location_stamp') {
        flushMultiline();
        overlayMergeSource = null;
        final segments = _stampSegments(_translate(c.text));
        if (segments[0].isNotEmpty || segments[1].isNotEmpty) {
          final location = ScriptLocationBlock(
            commandIndex: i,
            line: c.line,
            primary: segments[0].isNotEmpty ? segments[0] : segments[1],
            secondary: segments[0].isNotEmpty ? segments[1] : '',
          );
          _locations.add(location);
          currentTarget().add(location);
        }
        continue;
      }

      if (tag == 'image' || tag == 'showitem') {
        final key = c.value('image').trim();
        if (key.isEmpty) continue;
        flushMultiline();
        overlayMergeSource = null;
        final isCg = tag == 'image';
        // ShowItem 与 CG 资源均位于 images 目录（与 StagePainter 一致）。
        final uri = catalog.image(key, cg: isCg, kind: 'images');
        final item = ScriptCgItem(
          key: key,
          uri: uri,
          kindLabel: isCg ? 'CG' : '物品特写',
          commandIndex: i,
        );
        currentTarget().addCgItem(item, line: c.line);
        continue;
      }

      if (tag == 'largeimg') {
        final group = c.value('cggroup').trim();
        if (group.isEmpty) continue;
        flushMultiline();
        overlayMergeSource = null;
        final keys = group
            .split('/')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        for (final key in keys) {
          final uri = catalog.image(key, cg: true, kind: 'images');
          currentTarget().addCgItem(
            ScriptCgItem(
              key: key,
              uri: uri,
              kindLabel: '全景 CG',
              commandIndex: i,
            ),
            line: c.line,
          );
        }
        continue;
      }

      if (tag == 'video') {
        flushMultiline();
        overlayMergeSource = null;
        final uri = catalog.video(c.value('url'), c.value('res'));
        final label = uri != null && uri.pathSegments.isNotEmpty
            ? uri.pathSegments.last
            : (c.value('res').isNotEmpty ? c.value('res') : '剧情过场视频');
        currentTarget().add(
          ScriptVideoBlock(commandIndex: i, line: c.line, title: label),
        );
        continue;
      }

      if (tag == 'background') {
        final bg = c.value('image').trim();
        if (bg.isNotEmpty && lastBg != null && bg != lastBg) {
          currentTarget().addSceneBreak(commandIndex: i, line: c.line);
        }
        if (bg.isNotEmpty) lastBg = bg;
        continue;
      }

      if (tag == 'blocker') {
        final dark = _isBlockerDark(c);
        if (dark && !lastBlockerDark) {
          currentTarget().addSceneBreak(commandIndex: i, line: c.line);
        }
        lastBlockerDark = dark;
        continue;
      }
    }

    flushMultiline();
    closeAllFrames();

    final cleaned = _trimAndBackfillJumpTargets(root.blocks);
    return ScriptReaderDocument(
      title: resolvedTitle,
      isVideoOnly: isVideoOnly,
      blocks: List.unmodifiable(cleaned),
      totalLines: _ordinal,
      locations: List.unmodifiable(_locations),
    );
  }

  String _translate(String text, {bool keepNickname = false}) {
    final effectiveDoctor = doctorName.trim().isEmpty
        ? '博士'
        : doctorName.trim();
    return text.replaceAllMapped(
      RegExp(r'\{@([^}]+)\}'),
      (m) => m[1] == 'nickname'
          ? (keepNickname ? m[0]! : effectiveDoctor)
          : catalog.variables[m[1]]?.toString() ?? m[0]!,
    );
  }

  static List<String> _stampSegments(String content) {
    final segments = <String>['', ''];
    final regex = RegExp(r'<p\s*=\s*(\d+)>(.*?)(?:</>|$)', dotAll: true);
    var matched = false;
    for (final match in regex.allMatches(content)) {
      matched = true;
      final index = (int.tryParse(match[1] ?? '') ?? 1) - 1;
      if (index >= 0 && index < segments.length) {
        segments[index] = StoryEngine.plainText(match[2] ?? '').trim();
      }
    }
    if (!matched) segments[0] = StoryEngine.plainText(content).trim();
    return segments;
  }

  static bool _isBlockerDark(StoryCommand c) {
    final style = c.value('style', 'default');
    if (style == 'default' && c.value('image').isNotEmpty) return false;
    final toA = c.args.containsKey('a')
        ? (double.tryParse(c.value('a')) ?? 1).clamp(0.0, 1.0)
        : 1.0;
    if (toA < .6) return false;
    double ch(String k) => (double.tryParse(c.value(k)) ?? 0).clamp(0.0, 1.0);
    return ch('r') <= .05 && ch('g') <= .05 && ch('b') <= .05;
  }

  /// 清理首尾多余的场景分隔线，并为 CG/印章/视频/非阻塞贴纸回填最近的合法跳转目标
  /// （优先绑定后继首个停顿点，使 CG 切换时正好落在该 CG 出现后的首句对白上）。
  List<ScriptReaderBlock> _trimAndBackfillJumpTargets(
    List<ScriptReaderBlock> raw,
  ) {
    final list = <ScriptReaderBlock>[];
    for (final block in raw) {
      if (block is ScriptSceneBreakBlock) {
        if (list.isEmpty || list.last is ScriptSceneBreakBlock) continue;
        if (list.last is ScriptLocationBlock) continue;
      }
      if (block is ScriptDecisionBlock) {
        list.add(
          ScriptDecisionBlock(
            commandIndex: block.commandIndex,
            line: block.line,
            options: block.options,
            jumpTarget: block.jumpTarget,
            branches: [
              for (final branch in block.branches)
                ScriptBranchSection(
                  optionValues: branch.optionValues,
                  title: branch.title,
                  representativeValue: branch.representativeValue,
                  isDisabledOnly: branch.isDisabledOnly,
                  blocks: _trimAndBackfillJumpTargets(branch.blocks),
                ),
            ],
          ),
        );
      } else {
        list.add(block);
      }
    }
    while (list.isNotEmpty && list.last is ScriptSceneBreakBlock) {
      list.removeLast();
    }

    // 计算后继与前驱停顿点用于回填。
    final nextJump = List<ScriptJumpTarget?>.filled(list.length, null);
    ScriptJumpTarget? trailing;
    for (var i = list.length - 1; i >= 0; i--) {
      final own = list[i].jumpTarget;
      if (own != null) trailing = own;
      nextJump[i] = trailing;
    }

    ScriptJumpTarget? leading;
    for (var i = 0; i < list.length; i++) {
      final block = list[i];
      if (block.jumpTarget != null) {
        leading = block.jumpTarget;
        continue;
      }
      final fallback = nextJump[i] ?? leading;
      if (fallback == null) continue;
      if (block is ScriptCgBlock) {
        list[i] = block.withJumpTarget(fallback);
      } else if (block is ScriptLocationBlock) {
        list[i] = block.withJumpTarget(fallback);
      } else if (block is ScriptVideoBlock) {
        list[i] = block.withJumpTarget(fallback);
      } else if (block is ScriptLineBlock) {
        list[i] = block.withJumpTarget(fallback);
      }
    }
    return list;
  }
}

class _MultilineBuffer {
  int commandIndex = -1;
  int line = 0;
  String speaker = '';
  String text = '';
  String rawText = '';

  bool get hasContent => text.isNotEmpty;
}

class _BlockCollector {
  final List<ScriptReaderBlock> blocks = [];
  String? branchNote;

  void add(ScriptReaderBlock block) => blocks.add(block);

  bool canGroupSpeaker(String speaker) {
    if (speaker.trim().isEmpty || blocks.isEmpty) return false;
    final prev = blocks.last;
    return prev is ScriptLineBlock &&
        prev.kind == ScriptLineKind.dialogue &&
        prev.speaker == speaker &&
        prev.branchNote == branchNote;
  }

  void addSceneBreak({required int commandIndex, required int line}) {
    if (blocks.isEmpty) return;
    if (blocks.last is ScriptSceneBreakBlock ||
        blocks.last is ScriptLocationBlock) {
      return;
    }
    blocks.add(ScriptSceneBreakBlock(commandIndex: commandIndex, line: line));
  }

  void addCgItem(ScriptCgItem item, {required int line}) {
    if (blocks.isNotEmpty && blocks.last is ScriptCgBlock) {
      final prev = blocks.last as ScriptCgBlock;
      if (prev.items.any((existing) => existing.uri == item.uri)) {
        return;
      }
      blocks[blocks.length - 1] = ScriptCgBlock(
        commandIndex: prev.commandIndex,
        line: prev.line,
        items: [...prev.items, item],
      );
      return;
    }
    // 检查上一张非分隔块是否为同一张 CG，防止仅因切场/重复刷新而连贴两张相同 CG。
    for (var i = blocks.length - 1; i >= 0; i--) {
      final b = blocks[i];
      if (b is ScriptSceneBreakBlock) continue;
      if (b is ScriptCgBlock && b.items.last.uri == item.uri) return;
      break;
    }
    blocks.add(
      ScriptCgBlock(commandIndex: item.commandIndex, line: line, items: [item]),
    );
  }
}

class _BranchBucket {
  _BranchBucket({
    required this.key,
    required this.optionValues,
    required this.title,
    required this.representativeValue,
    required this.isDisabledOnly,
  });

  final String key;
  final List<String> optionValues;
  final String title;
  final String representativeValue;
  final bool isDisabledOnly;
  final _BlockCollector collector = _BlockCollector();
}

class _DecisionFrame {
  _DecisionFrame({
    required this.commandIndex,
    required this.line,
    required this.options,
    required this.jumpTarget,
  }) : _allValues = {for (final opt in options) opt.value};

  final int commandIndex;
  final int line;
  final List<ScriptDecisionOption> options;
  final ScriptJumpTarget jumpTarget;
  final Set<String> _allValues;

  final List<_BranchBucket> _buckets = [];
  _BranchBucket? _active;
  final _BlockCollector _preamble = _BlockCollector();

  bool get hasActiveBranch => _active != null;

  String? get activeRepresentativeValue => _active?.representativeValue;

  _BlockCollector currentTarget() => _active?.collector ?? _preamble;

  bool isConvergence(List<String> refs) {
    final set = refs.toSet();
    if (_allValues.isEmpty) return true;
    return set.containsAll(_allValues);
  }

  bool matchesSubset(List<String> refs) {
    if (refs.isEmpty) return false;
    return refs.every(_allValues.contains);
  }

  void activateRefs(List<String> refs) {
    final ordered = <String>[];
    for (final opt in options) {
      if (refs.contains(opt.value) && !ordered.contains(opt.value)) {
        ordered.add(opt.value);
      }
    }
    final key = ordered.join(';');
    for (final existing in _buckets) {
      if (existing.key == key) {
        _active = existing;
        return;
      }
    }
    final matchedOptions = [
      for (final opt in options)
        if (ordered.contains(opt.value)) opt,
    ];
    final enabled = matchedOptions.where((o) => !o.disabled).toList();
    final representative = enabled.isNotEmpty
        ? enabled.first.value
        : (matchedOptions.isNotEmpty ? matchedOptions.first.value : '');
    final title = matchedOptions.length == 1
        ? matchedOptions.first.label
        : '选项 ${matchedOptions.map((o) => o.index + 1).join(' · ')} 共通';
    final bucket = _BranchBucket(
      key: key,
      optionValues: ordered,
      title: title,
      representativeValue: representative,
      isDisabledOnly: enabled.isEmpty,
    );
    _buckets.add(bucket);
    _active = bucket;
  }

  /// 若决策没有产生任何分支（例如直接空 refs 汇合），将其后的共通内容暴露给外层保留。
  List<ScriptReaderBlock> get orphanPreamble => _buckets.isEmpty
      ? List<ScriptReaderBlock>.unmodifiable(_preamble.blocks)
      : const [];

  ScriptDecisionBlock buildBlock() {
    // 若存在进入首个 predicate 前的残余块，合并到首个分支；无分支时由 closeFrame 提升保留。
    if (_preamble.blocks.isNotEmpty && _buckets.isNotEmpty) {
      _buckets.first.collector.blocks.insertAll(0, _preamble.blocks);
    }
    return ScriptDecisionBlock(
      commandIndex: commandIndex,
      line: line,
      options: List.unmodifiable(options),
      jumpTarget: jumpTarget,
      branches: [
        for (final bucket in _buckets)
          if (bucket.collector.blocks.isNotEmpty)
            ScriptBranchSection(
              optionValues: List.unmodifiable(bucket.optionValues),
              title: bucket.title,
              representativeValue: bucket.representativeValue,
              isDisabledOnly: bucket.isDisabledOnly,
              blocks: List.unmodifiable(bucket.collector.blocks),
            ),
      ],
    );
  }
}

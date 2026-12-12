/// 剧本纯文本阅读模式切回剧场模式时的定位目标。
class ScriptJumpTarget {
  const ScriptJumpTarget({
    required this.commandIndex,
    this.choiceOverrides = const {},
  });

  /// 目标指令索引（0 起始，指向 StoryEngine.seekToCommand 可达的停顿点）。
  final int commandIndex;

  /// 重放经过分支决策时需选中的选项值，键为 decision 指令索引。
  final Map<int, String> choiceOverrides;
}

/// 剧本阅读文本行类别。
enum ScriptLineKind { dialogue, narration, subtitle, sticker, endtip }

/// 剧本阅读文档中的单个展示块。
sealed class ScriptReaderBlock {
  const ScriptReaderBlock({
    required this.commandIndex,
    required this.line,
    this.jumpTarget,
  });

  final int commandIndex;
  final int line;
  final ScriptJumpTarget? jumpTarget;
}

/// 角色对白、旁白、屏幕字幕、贴纸或片尾提示句。
final class ScriptLineBlock extends ScriptReaderBlock {
  const ScriptLineBlock({
    required super.commandIndex,
    required super.line,
    required this.kind,
    required this.speaker,
    required this.text,
    required this.rawSpeaker,
    required this.rawText,
    required this.plainText,
    required this.ordinal,
    this.groupedWithPrevious = false,
    this.branchNote,
    super.jumpTarget,
  });

  final ScriptLineKind kind;
  final String speaker;
  final String text;

  /// 保留 `{@nickname}` 占位符的原始说话人，用于写入台词摘录本。
  final String rawSpeaker;

  /// 保留 `{@nickname}` 占位符的原始文本，用于写入台词摘录本。
  final String rawText;

  /// 剥离富文本标签后的纯文本，用于关键词检索与剪贴板复制。
  final String plainText;

  /// 1 起始句序号，用于快速滑块与进度展示。
  final int ordinal;

  /// 与前一条同为同一说话人的连续对白，界面可省略重复头像与名字。
  final bool groupedWithPrevious;

  /// 复杂分支降级线性渲染时的条件说明（如「选项 2」）。
  final String? branchNote;

  bool get hasSpeaker => speaker.trim().isNotEmpty;

  ScriptLineBlock withJumpTarget(ScriptJumpTarget? target) => ScriptLineBlock(
    commandIndex: commandIndex,
    line: line,
    kind: kind,
    speaker: speaker,
    text: text,
    rawSpeaker: rawSpeaker,
    rawText: rawText,
    plainText: plainText,
    ordinal: ordinal,
    groupedWithPrevious: groupedWithPrevious,
    branchNote: branchNote,
    jumpTarget: target,
  );
}

/// 地点/时间印章分隔头（对应 `[animtext(name="group_location_stamp")]`）。
final class ScriptLocationBlock extends ScriptReaderBlock {
  const ScriptLocationBlock({
    required super.commandIndex,
    required super.line,
    required this.primary,
    this.secondary = '',
    super.jumpTarget,
  });

  final String primary;
  final String secondary;

  String get displayText =>
      secondary.isEmpty ? primary : '$primary · $secondary';

  ScriptLocationBlock withJumpTarget(ScriptJumpTarget? target) =>
      ScriptLocationBlock(
        commandIndex: commandIndex,
        line: line,
        primary: primary,
        secondary: secondary,
        jumpTarget: target,
      );
}

/// 场景切换轻量分隔线。
final class ScriptSceneBreakBlock extends ScriptReaderBlock {
  const ScriptSceneBreakBlock({
    required super.commandIndex,
    required super.line,
  });
}

/// 单张内联 CG、全景 CG 或物品特写条目。
class ScriptCgItem {
  const ScriptCgItem({
    required this.key,
    required this.uri,
    required this.kindLabel,
    required this.commandIndex,
    this.jumpTarget,
  });

  final String key;
  final Uri uri;
  final String kindLabel;
  final int commandIndex;
  final ScriptJumpTarget? jumpTarget;

  ScriptCgItem withJumpTarget(ScriptJumpTarget? target) => ScriptCgItem(
    key: key,
    uri: uri,
    kindLabel: kindLabel,
    commandIndex: commandIndex,
    jumpTarget: target,
  );
}

/// 内联 CG / 全景图 / 物品特写卡片；连续无对白间隔的差分 CG 聚合在同一卡片内。
final class ScriptCgBlock extends ScriptReaderBlock {
  const ScriptCgBlock({
    required super.commandIndex,
    required super.line,
    required this.items,
    super.jumpTarget,
  });

  final List<ScriptCgItem> items;

  ScriptCgBlock withJumpTarget(ScriptJumpTarget? target) => ScriptCgBlock(
    commandIndex: commandIndex,
    line: line,
    items: [for (final item in items) item.withJumpTarget(target)],
    jumpTarget: target,
  );
}

/// 过场视频占位卡（对应 `[Video]` 指令）。
final class ScriptVideoBlock extends ScriptReaderBlock {
  const ScriptVideoBlock({
    required super.commandIndex,
    required super.line,
    required this.title,
    super.jumpTarget,
  });

  final String title;

  ScriptVideoBlock withJumpTarget(ScriptJumpTarget? target) => ScriptVideoBlock(
    commandIndex: commandIndex,
    line: line,
    title: title,
    jumpTarget: target,
  );
}

/// 决策指令中的单个选项。
class ScriptDecisionOption {
  const ScriptDecisionOption({
    required this.index,
    required this.label,
    required this.value,
    this.disabled = false,
  });

  final int index;
  final String label;
  final String value;
  final bool disabled;
}

/// 选项分支下的一组响应内容（可能由多个选项共通）。
class ScriptBranchSection {
  const ScriptBranchSection({
    required this.optionValues,
    required this.title,
    required this.representativeValue,
    required this.blocks,
    this.isDisabledOnly = false,
  });

  final List<String> optionValues;
  final String title;
  final String representativeValue;
  final List<ScriptReaderBlock> blocks;
  final bool isDisabledOnly;

  int get lineCount => _countLines(blocks);
}

/// 选项分支折叠块（对应 `[Decision]` 及其关联 `[Predicate]` 区间）。
final class ScriptDecisionBlock extends ScriptReaderBlock {
  const ScriptDecisionBlock({
    required super.commandIndex,
    required super.line,
    required this.options,
    required this.branches,
    super.jumpTarget,
  });

  final List<ScriptDecisionOption> options;
  final List<ScriptBranchSection> branches;

  bool get hasBranchContent => branches.any((branch) => branch.blocks.isNotEmpty);
}

/// 指令在阅读文档中的定位结果；若目标位于折叠分支内，一并标出需展开的分支路径。
class ScriptBlockLocation {
  const ScriptBlockLocation({
    required this.topLevelIndex,
    this.commandIndex,
    this.expandedBranches = const {},
  });

  final int topLevelIndex;
  final int? commandIndex;

  /// 需要自动展开的分支集合：键为 `ScriptDecisionBlock.commandIndex`，值为分支下标集合。
  final Map<int, Set<int>> expandedBranches;
}

/// 幕内关键词搜索的单条命中结果。
class ScriptSearchMatch {
  const ScriptSearchMatch({
    required this.topLevelIndex,
    required this.commandIndex,
    this.expandedBranches = const {},
  });

  final int topLevelIndex;
  final int commandIndex;
  final Map<int, Set<int>> expandedBranches;
}

/// 一幕剧情经静态扫描结构化后的阅读文档。
class ScriptReaderDocument {
  const ScriptReaderDocument({
    required this.title,
    required this.isVideoOnly,
    required this.blocks,
    required this.totalLines,
    required this.locations,
  });

  final String title;
  final bool isVideoOnly;
  final List<ScriptReaderBlock> blocks;
  final int totalLines;
  final List<ScriptLocationBlock> locations;

  /// 根据脚本指令索引定位最接近的顶层阅读块及需要展开的分支。
  ScriptBlockLocation? locateCommand(int commandIndex) {
    if (blocks.isEmpty) return null;
    for (var i = 0; i < blocks.length; i++) {
      final match = _locateInBlock(blocks[i], commandIndex, topLevelIndex: i);
      if (match != null) return match;
    }
    // 未精确命中（例如指令是背景/音效/延迟），回退到不超过该索引的最近顶层块。
    var fallback = 0;
    for (var i = 0; i < blocks.length; i++) {
      if (blocks[i].commandIndex <= commandIndex) {
        fallback = i;
      } else {
        break;
      }
    }
    return ScriptBlockLocation(
      topLevelIndex: fallback,
      commandIndex: blocks[fallback].commandIndex,
    );
  }

  /// 在全篇（含折叠分支内）按大小写不敏感子串检索说话人、对白、地点印章与选项文本。
  List<ScriptSearchMatch> search(String rawQuery) {
    final query = rawQuery.trim().toLowerCase();
    if (query.isEmpty) return const [];
    final results = <ScriptSearchMatch>[];
    for (var i = 0; i < blocks.length; i++) {
      _searchInBlock(
        blocks[i],
        query,
        topLevelIndex: i,
        inheritedExpanded: const {},
        out: results,
      );
    }
    return results;
  }

  /// 计算每个顶层块末尾所对应的句序号，用于快速滑块预览。
  int ordinalAtTopLevel(int index) {
    if (blocks.isEmpty) return 0;
    final clamped = index.clamp(0, blocks.length - 1);
    for (var i = clamped; i >= 0; i--) {
      final ord = _lastOrdinalInBlock(blocks[i]);
      if (ord > 0) return ord;
    }
    return 0;
  }

  /// 查找顶层块之前的最近地点印章文案，供快速滑块悬浮提示。
  String? locationLabelAtTopLevel(int index) {
    if (blocks.isEmpty) return null;
    final clamped = index.clamp(0, blocks.length - 1);
    for (var i = clamped; i >= 0; i--) {
      final block = blocks[i];
      if (block is ScriptLocationBlock) return block.displayText;
    }
    return null;
  }

  /// 返回顶层块对应的摘要标签（说话人、印章或选项提示），供快速滑块悬浮提示。
  String previewLabelAtTopLevel(int index) {
    if (blocks.isEmpty) return '';
    final clamped = index.clamp(0, blocks.length - 1);
    for (var i = clamped; i >= 0; i--) {
      final label = _previewInBlock(blocks[i]);
      if (label.isNotEmpty) return label;
    }
    return '';
  }
}

int _countLines(List<ScriptReaderBlock> blocks) {
  var total = 0;
  for (final block in blocks) {
    if (block is ScriptLineBlock) {
      total++;
    } else if (block is ScriptDecisionBlock) {
      for (final branch in block.branches) {
        total += branch.lineCount;
      }
    }
  }
  return total;
}

int _lastOrdinalInBlock(ScriptReaderBlock block) {
  if (block is ScriptLineBlock) return block.ordinal;
  if (block is ScriptDecisionBlock) {
    for (var i = block.branches.length - 1; i >= 0; i--) {
      final list = block.branches[i].blocks;
      for (var j = list.length - 1; j >= 0; j--) {
        final ord = _lastOrdinalInBlock(list[j]);
        if (ord > 0) return ord;
      }
    }
  }
  return 0;
}

String _previewInBlock(ScriptReaderBlock block) => switch (block) {
  ScriptLineBlock(:final speaker, :final plainText) =>
    speaker.isNotEmpty
        ? '$speaker：${_truncate(plainText, 18)}'
        : _truncate(plainText, 22),
  ScriptLocationBlock(:final displayText) => displayText,
  ScriptDecisionBlock(:final options) =>
    options.isEmpty ? '选项分支' : '选项：${_truncate(options.first.label, 18)}',
  ScriptCgBlock(:final items) =>
    items.isEmpty ? 'CG' : '${items.first.kindLabel} · ${items.first.key}',
  ScriptVideoBlock(:final title) => '过场视频 · $title',
  ScriptSceneBreakBlock() => '',
};

String _truncate(String value, int maxChars) {
  final singleLine = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (singleLine.length <= maxChars) return singleLine;
  return '${singleLine.substring(0, maxChars)}…';
}

ScriptBlockLocation? _locateInBlock(
  ScriptReaderBlock block,
  int targetCommandIndex, {
  required int topLevelIndex,
  Map<int, Set<int>> inheritedExpanded = const {},
}) {
  if (block.commandIndex == targetCommandIndex) {
    return ScriptBlockLocation(
      topLevelIndex: topLevelIndex,
      commandIndex: block.commandIndex,
      expandedBranches: inheritedExpanded,
    );
  }
  if (block is ScriptCgBlock) {
    for (final item in block.items) {
      if (item.commandIndex == targetCommandIndex) {
        return ScriptBlockLocation(
          topLevelIndex: topLevelIndex,
          commandIndex: block.commandIndex,
          expandedBranches: inheritedExpanded,
        );
      }
    }
  }
  if (block is ScriptDecisionBlock) {
    for (var b = 0; b < block.branches.length; b++) {
      final nextExpanded = <int, Set<int>>{
        for (final entry in inheritedExpanded.entries)
          entry.key: {...entry.value},
        block.commandIndex: {
          ...?inheritedExpanded[block.commandIndex],
          b,
        },
      };
      for (final child in block.branches[b].blocks) {
        final match = _locateInBlock(
          child,
          targetCommandIndex,
          topLevelIndex: topLevelIndex,
          inheritedExpanded: nextExpanded,
        );
        if (match != null) return match;
      }
    }
  }
  return null;
}

void _searchInBlock(
  ScriptReaderBlock block,
  String query, {
  required int topLevelIndex,
  required Map<int, Set<int>> inheritedExpanded,
  required List<ScriptSearchMatch> out,
}) {
  if (block is ScriptLineBlock) {
    if (block.plainText.toLowerCase().contains(query) ||
        block.speaker.toLowerCase().contains(query)) {
      out.add(
        ScriptSearchMatch(
          topLevelIndex: topLevelIndex,
          commandIndex: block.commandIndex,
          expandedBranches: inheritedExpanded,
        ),
      );
    }
    return;
  }
  if (block is ScriptLocationBlock) {
    if (block.displayText.toLowerCase().contains(query)) {
      out.add(
        ScriptSearchMatch(
          topLevelIndex: topLevelIndex,
          commandIndex: block.commandIndex,
          expandedBranches: inheritedExpanded,
        ),
      );
    }
    return;
  }
  if (block is ScriptDecisionBlock) {
    if (block.options.any((opt) => opt.label.toLowerCase().contains(query))) {
      out.add(
        ScriptSearchMatch(
          topLevelIndex: topLevelIndex,
          commandIndex: block.commandIndex,
          expandedBranches: inheritedExpanded,
        ),
      );
    }
    for (var b = 0; b < block.branches.length; b++) {
      final nextExpanded = <int, Set<int>>{
        for (final entry in inheritedExpanded.entries)
          entry.key: {...entry.value},
        block.commandIndex: {
          ...?inheritedExpanded[block.commandIndex],
          b,
        },
      };
      for (final child in block.branches[b].blocks) {
        _searchInBlock(
          child,
          query,
          topLevelIndex: topLevelIndex,
          inheritedExpanded: nextExpanded,
          out: out,
        );
      }
    }
  }
}

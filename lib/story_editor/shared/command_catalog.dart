import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 指令对播放与导出的支持程度。
///
/// - [full]：检查器字段、播放器运行路径与指令导出都可用。
/// - [partial]：播放器可运行、可导出，但检查器只覆盖部分参数，其余需改原文。
/// - [rawOnly]：目录没有可靠运行语义，只能保留原文，不能声称支持播放。
enum CommandSupport { full, partial, rawOnly }

/// 单个指令参数的编辑与运行语义。
class CommandArgument {
  const CommandArgument({
    required this.key,
    required this.label,
    required this.type,
    this.inspectorInitial = '',
    this.options = const {},
    this.runtimeDefault = '',
    this.omittedBehavior = '',
    this.runtimeNote = '',
    this.unit = '',
    this.min,
    this.max,
    this.pairsWith = const [],
    this.excludes = const [],
    this.assetType,
  });

  final String key, label;
  final FieldType type;

  /// 检查器预填值；只是编辑便利，不代表播放器在参数省略时的行为。
  final String inspectorInitial;
  final Map<String, String> options;

  /// 参数省略时播放器实际采用的默认值（已按源码确认）。
  final String runtimeDefault;
  final String omittedBehavior;
  final String runtimeNote;
  final String unit;
  final double? min, max;

  /// 需要同时出现的参数。
  final List<String> pairsWith;

  /// 同时出现时后者覆盖前者或彼此冲突的参数。
  final List<String> excludes;

  /// 素材字段对应的资源类型（背景、CG、立绘、音乐、音效、特效）。
  final FieldType? assetType;

  Map<String, Object?> toJson() => {
    'key': key,
    'label': label,
    'type': type.name,
    if (inspectorInitial.isNotEmpty) 'inspectorInitial': inspectorInitial,
    if (options.isNotEmpty) 'options': options,
    if (runtimeDefault.isNotEmpty) 'runtimeDefault': runtimeDefault,
    if (omittedBehavior.isNotEmpty) 'omittedBehavior': omittedBehavior,
    if (runtimeNote.isNotEmpty) 'runtimeNote': runtimeNote,
    if (unit.isNotEmpty) 'unit': unit,
    if (min != null) 'min': min,
    if (max != null) 'max': max,
    if (pairsWith.isNotEmpty) 'pairsWith': pairsWith,
    if (excludes.isNotEmpty) 'excludes': excludes,
    if (assetType != null) 'assetType': assetType!.name,
  };
}

/// 目录中的一条指令定义。
class CommandDefinition {
  const CommandDefinition({
    required this.name,
    required this.title,
    required this.description,
    required this.category,
    required this.support,
    required this.supportNote,
    this.pinyin = '',
    this.arguments = const [],
    this.runtimeSummary = '',
    this.inheritsState = const [],
    this.clearsDialogue = false,
    this.examples = const [],
  });

  final String name, title, description, category, supportNote, pinyin;
  final CommandSupport support;
  final List<CommandArgument> arguments;
  final String runtimeSummary;

  /// 该指令会在后续分镜继续生效的状态（如 background、music）。
  final List<String> inheritsState;
  final bool clearsDialogue;

  /// 可复制的原文示例。
  final List<String> examples;

  bool get isEditable => support != CommandSupport.rawOnly;
  bool get playable => support != CommandSupport.rawOnly;
  bool get exportable => support != CommandSupport.rawOnly;

  CommandDefinition withoutExamples() => CommandDefinition(
    name: name,
    title: title,
    description: description,
    category: category,
    support: support,
    supportNote: supportNote,
    pinyin: pinyin,
    arguments: arguments,
    runtimeSummary: runtimeSummary,
    inheritsState: inheritsState,
    clearsDialogue: clearsDialogue,
  );

  Map<String, Object?> toJson() => {
    'name': name,
    'title': title,
    'description': description,
    'category': category,
    'support': support.name,
    'supportNote': supportNote,
    'playable': playable,
    'exportable': exportable,
    'editable': isEditable,
    if (runtimeSummary.isNotEmpty) 'runtimeSummary': runtimeSummary,
    if (inheritsState.isNotEmpty) 'inheritsState': inheritsState,
    if (clearsDialogue) 'clearsDialogue': clearsDialogue,
    if (arguments.isNotEmpty)
      'arguments': [for (final argument in arguments) argument.toJson()],
    if (examples.isNotEmpty) 'examples': examples,
  };
}

/// 常见演出配方：把多条指令组成一个可播放的片段。
class CommandRecipe {
  const CommandRecipe({
    required this.id,
    required this.title,
    required this.description,
    required this.commands,
    this.notes = const [],
    this.affectedFollowingBeats = false,
  });

  final String id, title, description;
  final List<String> commands;
  final List<String> notes;

  /// 配方里的指令是否会继续影响后续分镜（切场类通常为 true）。
  final bool affectedFollowingBeats;

  Map<String, Object?> toJson() => {
    'id': id,
    'title': title,
    'description': description,
    'commands': commands,
    'notes': notes,
    'affectedFollowingBeats': affectedFollowingBeats,
  };
}

/// 指令查询结果。
class CommandQueryResult {
  const CommandQueryResult({
    required this.commands,
    required this.recipes,
    this.unknownCommands = const [],
    this.note = CommandCatalog.unknownCommandNote,
    this.compact = false,
  });

  final List<CommandDefinition> commands;
  final List<CommandRecipe> recipes;

  /// 检索到名称但目录没有运行语义的 tag。
  final List<String> unknownCommands;
  final String note;

  /// 是否为无过滤查询的紧凑索引。
  final bool compact;

  Map<String, Object?> toJson() => compact
      ? {
          'commands': [
            for (final command in commands)
              {
                'name': command.name,
                'title': command.title,
                'category': command.category,
                'description': command.description,
                'support': command.support.name,
                'args': [
                  for (final argument in command.arguments) argument.key,
                ],
              },
          ],
          'recipes': [
            for (final recipe in recipes)
              {'id': recipe.id, 'title': recipe.title},
          ],
          'unknownCommands': unknownCommands,
          'note': note,
        }
      : {
          'commands': [for (final command in commands) command.toJson()],
          'recipes': [for (final recipe in recipes) recipe.toJson()],
          'unknownCommands': unknownCommands,
          'note': note,
        };
}

/// 基于 `editorFields`、`editorCommandDescriptions` 与 `rawTagNames` 的指令目录。
///
/// 目录只声明能从源码确认的语义：检查器初值与参数省略后的运行默认值分开给出；
/// 未登记的 tag 一律 [CommandSupport.rawOnly]，不会被写进可播放配方。
class CommandCatalog {
  CommandCatalog._(this._commands, this._recipes);

  static final CommandCatalog instance = CommandCatalog._(
    _buildCommands(),
    _buildRecipes(),
  );

  final Map<String, CommandDefinition> _commands;
  final List<CommandRecipe> _recipes;

  static const unknownCommandNote =
      '未出现在本目录的 tag 仅保留原文，不可宣称支持播放，也不应写进可播放配方。';

  List<String> get categories => [
    for (final category in _categories.values.toSet()) category,
  ]..sort();

  CommandDefinition? command(String name) => _commands[name.trim().toLowerCase()];

  /// 查询指令与配方。
  ///
  /// [commandName] 与 [commandNames] 会合并去重并优先于其他筛选；未知名称会进入 [CommandQueryResult.unknownCommands]。
  /// [compact] 为 null 时，仅精确指定 [commandName] 或 [commandNames] 返回完整定义，
  /// 无过滤或按 [keyword]/[category] 检索默认返回紧凑索引以控制上下文体积。
  CommandQueryResult query({
    String? keyword,
    String? category,
    String? commandName,
    List<String>? commandNames,
    bool includeExamples = true,
    bool? compact,
  }) {
    final unknown = <String>[];
    var commands = _commands.values.toList();
    final term = keyword?.trim().toLowerCase() ?? '';
    final categoryTerm = category?.trim() ?? '';
    final nameTerm = commandName?.trim() ?? '';
    final requestedNames = <String>{
      if (nameTerm.isNotEmpty) nameTerm.toLowerCase(),
      if (commandNames != null)
        for (final raw in commandNames)
          if (raw.trim().isNotEmpty) raw.trim().toLowerCase(),
    };
    final hasNameFilter = requestedNames.isNotEmpty;
    final effectiveCompact = compact ?? !hasNameFilter;
    if (hasNameFilter) {
      final matched = <CommandDefinition>[];
      for (final name in requestedNames) {
        final match = _commands[name];
        if (match == null) {
          unknown.add(name);
        } else {
          matched.add(match);
        }
      }
      commands = matched;
    } else {
      if (term.isNotEmpty) {
        commands = commands.where((command) => _matches(command, term)).toList();
      }
      if (categoryTerm.isNotEmpty) {
        commands = commands
            .where((command) => command.category == categoryTerm)
            .toList();
      }
    }
    // 名称检索结果保持目录顺序，避免同一批参数出现随机顺序。
    commands.sort((a, b) => a.name.compareTo(b.name));
    return CommandQueryResult(
      commands: [
        for (final command in commands)
          if (includeExamples) command else command.withoutExamples(),
      ],
      recipes: !hasNameFilter ? _recipes : const [],
      unknownCommands: unknown,
      note: effectiveCompact
          ? '当前为紧凑索引；传 commands（推荐批量）或 command 可获取精确指令的完整参数语义与示例。\n$unknownCommandNote'
          : unknownCommandNote,
      compact: effectiveCompact,
    );
  }

  bool _matches(CommandDefinition command, String term) =>
      command.name.contains(term) ||
      command.pinyin.contains(term) ||
      command.title.toLowerCase().contains(term) ||
      command.description.contains(term) ||
      command.category.contains(term) ||
      command.arguments.any(
        (argument) =>
            argument.key.contains(term) ||
            argument.label.contains(term) ||
            argument.options.values.any((value) => value.contains(term)),
      );

  static const _categories = <String, String>{
    'dialogue': '对白与文字',
    'dialog': '对白与文字',
    'subtitle': '对白与文字',
    'sticker': '对白与文字',
    'background': '画面',
    'image': '画面',
    'character': '画面',
    'charslot': '画面',
    'charactercutin': '画面',
    'blocker': '画面',
    'curtain': '画面',
    'backgroundtween': '画面',
    'imagetween': '画面',
    'cameraeffect': '画面',
    'camerashake': '画面',
    'focusout': '画面',
    'focusparam': '画面',
    'showitem': '画面',
    'hideitem': '画面',
    'interlude': '画面',
    'playmusic': '音频',
    'stopmusic': '音频',
    'musicvolume': '音频',
    'playsound': '音频',
    'stopsound': '音频',
    'soundvolume': '音频',
    'delay': '流程',
    'decision': '流程',
    'predicate': '流程',
    'label': '流程',
    'warp': '流程',
    'bgeffect': '特效',
    'effect': '特效',
  };

  /// 播放器注册但检查器未覆盖全部参数的 tag。
  static const _partialTags = {'showitem', 'hideitem', 'sticker'};

  static const _stateByCommand = <String, List<String>>{
    'background': ['background'],
    'image': ['image'],
    'character': ['character'],
    'charslot': ['character'],
    'charactercutin': ['characterCutin'],
    'subtitle': ['subtitle'],
    'playmusic': ['music'],
    'stopmusic': ['music'],
    'musicvolume': ['music'],
    'playsound': ['sound'],
    'stopsound': ['sound'],
    'soundvolume': ['sound'],
    'cameraeffect': ['cameraEffect'],
    'focusparam': ['focusParam'],
    'curtain': ['curtain'],
    'blocker': ['blocker'],
    'bgeffect': ['backgroundEffect'],
  };

  static const _runtimeSummaries = <String, String>{
    'dialogue':
        '命令队列在此停住，等待玩家点击或自动播放推进；text 为空时只隐藏对白框并结束等待。',
    'dialog': '无参数，立即隐藏对白框、清空说话人并从所有幕间窗格撤下语音，不等待输入。',
    'background':
        '按 fadetime 交叉淡化到新背景；image 留空时淡出并移除现有背景。常规全屏背景建议传 screenadapt="coverall" 铺满 16:9 舞台，省略时按原图比例显示可能出现四周黑边。省略 block 时不等待过渡结束。',
    'image':
        '与 background 同构，但作用于插图 / CG 图层，可多张叠加。全屏 CG（含尺寸小于 1280×720 的自定义或生成图）建议传 screenadapt="coverall" 铺满 16:9 舞台；需要纯净全屏 CG 时可先清理或隐藏遮挡立绘。',
    'character':
        '旧版双人立绘指令：name 为空串按 charslot 处理；fadetime 默认 0.15 秒，过渡在继续前完成，没有 block 开关。',
    'charslot':
        '按 slot 更新单个立绘位；省略 slot（如 [charslot(duration=0.3)]）会淡出并清除全部立绘；清空单个槽位可传 name="char_empty"（如 [charslot(slot="l", name="char_empty")]）。isblock 省略时按 false，动作在后台推进、不等待完成，只有显式 isblock=true 且 end 不为 false 才等待；duration 省略为 0 即瞬变。',
    'charactercutin':
        '弹出独立特写窗口；name 留空关闭窗口，窗口参数按 widgetid 复用。省略 block 时不等展开动画结束。',
    'subtitle': '在舞台坐标叠加无框文字；text 留空清除全部舞台文字，其他样式参数同时失效。',
    'playmusic':
        '在 music 通道起播，intro 先播前奏；delay 参数（检查器未展示）延后起播且不阻塞剧情，volume 默认 1，crossfade 默认 0.4 秒。',
    'stopmusic':
        '只对 music 通道启动淡出并在 fadetime 秒后释放资源，不阻塞后续指令；fadetime 省略为 0 即立即停止。',
    'musicvolume':
        '对正在播放的 music 通道做音量过渡，不重新起播、不换曲；volume 省略回到 1，fadetime 省略为 0 即立即变化。',
    'playsound':
        '按 channel（省略时用 key）占用音效通道；loop 省略为 false 只播一次，volume 默认 1。',
    'stopsound':
        'channel 留空停止 music 以外的全部音效通道；fadetime 省略为 0 即立即停止。',
    'soundvolume': '对指定音效通道做音量过渡；volume 省略回到 1，fadetime 省略为 0。',
    'delay': '阻塞命令队列，按 time 秒（随倍速缩放）等待后继续；time 省略为 0 秒即不等待。',
    'decision': '暂停推进并弹出选项按钮，选项值写回分支状态，由后续 predicate 决定是否执行。',
    'predicate':
        '开启条件块：只执行匹配当前选项值的内容；references 留空表示所有分支在此汇合。',
    'label': '只登记跳转锚点，不产生演出；名称需在同一作品内唯一。',
    'warp': '立即跳转到 label 标记的位置，跳过的内容不会播放；目标缺失时校验报错。',
    'blocker':
        '用纯色幕布做淡入或滑动过渡；不透明度 a 省略时保持 1（覆盖画面），写 a=0 才撤除；block 省略时不等待过渡结束。',
    'curtain':
        '从指定方向推入宽幅遮挡幕布；direction 留空清除全部幕布，fadetime 默认 0.4 秒，block 省略时不等待。',
    'backgroundtween':
        '对背景做位移 / 缩放动画；loop 为 true 时循环播放且 block 不再等待，duration 默认 0 秒即瞬变。',
    'imagetween': '对插图做位移 / 缩放动画，语义与 backgroundtween 相同。',
    'cameraeffect':
        '叠加灰度或反色滤镜；keep 默认 false 只在本次过渡后恢复原样，写 keep=true 才会持续影响后续分镜。',
    'camerashake':
        '启动画面震动；首次开启时 block 省略按 true 等待本次震动结束，duration 为负表示持续震动，需 stop=true 结束。',
    'focusout': '对背景 / 立绘 / 插图做模糊过渡；to 为 0 时恢复清晰，duration 默认 0 秒即瞬变。',
    'focusparam': '设置失焦时的模糊与附加滤镜样式，影响之后所有 focusout。',
    'bgeffect': '持续播放粒子或氛围特效，name 留空清除对应图层。',
    'effect': '触发一次闪光、斩击等瞬间特效，播完即结束。',
  };

  static const _unitByKey = {
    'fadetime': '秒',
    'duration': '秒',
    'delay': '秒',
    'time': '秒',
    'crossfade': '秒',
    'volume': '0–1',
    'a': '0–1',
    'afrom': '0–1',
    'ato': '0–1',
    'amount': '0–1',
    'initamount': '0–1',
    'fillfrom': '0–1',
    'fillto': '0–1',
    'blur': '0–1',
    'from': '0–1',
    'to': '0–1',
  };

  static const _boundedKeys = {
    'volume',
    'a',
    'afrom',
    'ato',
    'amount',
    'initamount',
    'fillfrom',
    'fillto',
    'blur',
    'from',
    'to',
  };

  /// 按源码确认过的“参数省略时”运行默认值。
  static const _runtimeDefaults = <String, Map<String, String>>{
    'background': {'fadetime': '0'},
    'image': {'fadetime': '0'},
    'character': {'fadetime': '0.15'},
    'charactercutin': {'fadetime': '0.4'},
    'curtain': {'fadetime': '0.4'},
    'cameraeffect': {'fadetime': '0.4', 'keep': 'false'},
    'camerashake': {'duration': '-1'},
    'focusout': {'duration': '0'},
    'blocker': {'fadetime': '0', 'a': '1'},
    'charslot': {'isblock': 'false'},
    'delay': {'time': '0'},
    'playmusic': {'volume': '1', 'crossfade': '0.4'},
    'stopmusic': {'fadetime': '0'},
    'musicvolume': {'volume': '1', 'fadetime': '0'},
    'playsound': {'volume': '1'},
    'stopsound': {'fadetime': '0'},
    'soundvolume': {'volume': '1', 'fadetime': '0'},
    'backgroundtween': {'duration': '0'},
    'imagetween': {'duration': '0'},
  };

  /// 检查器初值与运行默认值不同、或省略行为需要单独解释的参数。
  static const _argNotes = <String, String>{
    'block': '省略按 false：指令在后台推进，不等待演出结束；只有显式 block=true 才阻塞。',
    'isblock': '省略按 false：立绘动作在后台推进，不等待完成；只有显式 isblock=true 才等待。',
    'charslot.isblock':
        '省略按 false 且不会回退到 block；charslot 不读取 block 参数。显式 isblock=true 时若 end=false 仍不等待。',
    'charslot.name':
        '须填写 asset_search 返回的官方立绘键（如 char_002_amiya_1、char_002_amiya_1#1）或本地素材键 local_*，不要填写中文角色名。',
    'charslot.afrom': '必须与 ato 同时填写，只写一个不会生效。',
    'charslot.ato': '必须与 afrom 同时填写，只写一个不会生效。',
    'charslot.bstart': '顶部黑化起点，-1 关闭该效果。',
    'charslot.bend': '顶部黑化终点，大于 0 才生效。',
    'background.screenadapt':
        '常规全屏背景建议传 coverall 铺满 16:9 舞台；省略时按原图比例显示，比例不匹配时可能出现四周黑边。',
    'image.screenadapt':
        '全屏 CG（含尺寸小于 1280×720 的自定义或生成图）建议传 coverall 铺满 16:9 舞台；省略时按原图比例显示可能留边。需要纯净全屏 CG 时可先清理或隐藏遮挡立绘。',
    'blocker.a': '不透明度省略时保持 1（覆盖画面），写 a=0 才撤除遮罩。',
    'blocker.afrom': '显式给出起始不透明度时从该值过渡到 a。',
    'blocker.inverse': '仅 style=slider / verticalslider 时有效。',
    'decision.values': '数量必须与 options 一致，否则校验报错。',
    'decision.options': '分号分隔；空选项不生成按钮。',
    'predicate.references': '留空表示所有分支在此汇合，总会执行。',
    'warp.name': '必须指向已存在的 label，否则校验报错。',
    'musicvolume.volume': '只改当前曲目音量，省略回到 1；不会重新起播。',
    'stopmusic.fadetime': '省略为 0 立即停止；大于 0 会在后台淡出且不阻塞剧情。',
    'delay.time': '按秒等待并阻塞推进，随播放倍速缩放；省略为 0 秒即不等待。',
    'camerashake.duration': '负值表示持续震动，必须再发 stop=true 结束；省略为 -1。',
    'camerashake.stop': '写 true 立即停止并清空震动状态。',
    'cameraeffect.keep': '默认 false 只在本次过渡后恢复原样；需要持续影响后续分镜时显式 keep=true。',
    'playmusic.delay': '检查器未展示该参数：起播延后但不阻塞剧情。',
    'playmusic.crossfade': '与上一首曲目交叉淡化；省略为 0.4 秒。',
    'focusout.duration': '引擎读取 duration；省略为 0 秒即瞬变，检查器初值 0.5 仅作编辑预填。',
    'dialog': '无参数指令；写任何参数都不会改变行为。',
  };

  static Map<String, CommandDefinition> _buildCommands() {
    final commands = <String, CommandDefinition>{};
    for (final entry in editorFields.entries) {
      final name = entry.key;
      final (title, fields) = entry.value;
      commands[name] = CommandDefinition(
        name: name,
        title: title,
        description:
            editorCommandDescriptions[name] ?? rawTagNames[name] ?? title,
        category: _categories[name] ?? '其他',
        support:
            editorCommandDescriptions.containsKey(name) ||
                editorFields.containsKey(name)
            ? CommandSupport.full
            : CommandSupport.partial,
        supportNote: '检查器字段、播放器运行与指令导出均可用。',
        pinyin: editorCommandPinyin[name] ?? '',
        arguments: [
          for (final field in fields) _argument(name, field),
        ],
        runtimeSummary: _runtimeSummaries[name] ?? '',
        inheritsState: _stateByCommand[name] ?? const [],
        clearsDialogue: name == 'dialog',
        examples: _examples[name] ?? const [],
      );
    }
    for (final entry in rawTagNames.entries) {
      final name = entry.key;
      if (commands.containsKey(name)) continue;
      final partial = _partialTags.contains(name);
      commands[name] = CommandDefinition(
        name: name,
        title: entry.value,
        description: entry.value,
        category: _categories[name] ?? '其他',
        support: partial ? CommandSupport.partial : CommandSupport.rawOnly,
        supportNote: partial
            ? '播放器已注册该指令，但检查器没有字段；参数只能在原文中维护。'
            : '目录没有可确认的运行语义，仅保留原文，不声明支持播放。',
        pinyin: editorCommandPinyin[name] ?? '',
        runtimeSummary: _runtimeSummaries[name] ?? '',
        inheritsState: _stateByCommand[name] ?? const [],
      );
    }
    return commands;
  }

  static CommandArgument _argument(String command, EditorField field) {
    final runtimeDefault =
        _runtimeDefaults[command]?[field.key] ??
        (field.type == FieldType.toggle ? 'false' : field.initial);
    final bounded = _boundedKeys.contains(field.key);
    final note = _argNotes['$command.${field.key}'] ?? _argNotes[field.key];
    return CommandArgument(
      key: field.key,
      label: field.label,
      type: field.type,
      inspectorInitial: field.initial,
      options: field.options,
      runtimeDefault: runtimeDefault,
      omittedBehavior: note ?? _defaultOmittedBehavior(field, runtimeDefault),
      runtimeNote: note ?? '',
      unit: _unitByKey[field.key] ?? '',
      min: bounded && field.type == FieldType.number ? 0 : null,
      max: bounded && field.type == FieldType.number ? 1 : null,
      pairsWith: switch (field.key) {
        'afrom' => const ['ato'],
        'ato' => const ['afrom'],
        'bstart' => const ['bend'],
        'bend' => const ['bstart'],
        _ => const [],
      },
      excludes: const [],
      assetType: field.isAsset ? field.type : null,
    );
  }

  static String _defaultOmittedBehavior(EditorField field, String runtime) {
    switch (field.type) {
      case FieldType.toggle:
        return '省略按 false';
      case FieldType.number:
        return runtime.isEmpty
            ? '省略时不改变当前状态'
            : _defaultNumberText(runtime, _unitByKey[field.key] ?? '');
      case FieldType.choice:
        final label = field.options[runtime];
        return runtime.isEmpty
            ? '省略时不改变当前状态'
            : '省略时按「${label ?? runtime}」';
      case FieldType.text:
      case FieldType.multiline:
      case FieldType.background:
      case FieldType.cg:
      case FieldType.character:
      case FieldType.music:
      case FieldType.sound:
      case FieldType.fx:
        return runtime.isEmpty ? '省略时留空（不设置该状态）' : '省略时使用「$runtime」';
    }
  }

  static String _defaultNumberText(String runtime, String unit) {
    if (unit.isEmpty) return '省略时运行默认 $runtime';
    // 范围类单位（如 0–1）加括号，避免拼成 10–1 这类歧义文本。
    if (unit.contains('–')) return '省略时运行默认 $runtime（$unit）';
    return '省略时运行默认 $runtime$unit';
  }

  static const _examples = <String, List<String>>{
    'dialogue': ['[dialogue name="阿米娅" text="你终于到了。"]'],
    'dialog': ['[dialog]'],
    'background': [
      '[background image="bg_corridor" screenadapt="coverall" fadetime=0.4 block=true]',
    ],
    'image': [
      '[image image="cg_001" screenadapt="coverall" fadetime=0.3 block=true]',
    ],
    'charslot': [
      '[charslot slot=l name="char_002_amiya_1" action=move posfrom="0.2,0.5" posto="0.3,0.5" duration=0.4 isblock=true]',
    ],
    'subtitle': ['[subtitle text="三天后" x=240 y=300 size=36 alignment=center]'],
    'playmusic': ['[playmusic key="bgm_main" volume=0.8 crossfade=0.5]'],
    'stopmusic': ['[stopmusic fadetime=1.5]'],
    'musicvolume': ['[musicvolume volume=0.2 fadetime=0.5]'],
    'delay': ['[delay time=2]'],
    'decision': ['[decision options="继续;离开" values="1;2"]'],
    'predicate': ['[predicate references="1;2"]'],
    'label': ['[label name="after_choice"]'],
    'warp': ['[warp name="after_choice"]'],
    'blocker': [
      '[blocker r=0 g=0 b=0 a=1 fadetime=0.2 block=true]',
      '[blocker a=0 fadetime=0.3 block=true]',
    ],
  };

  static List<CommandRecipe> _buildRecipes() => const [
    CommandRecipe(
      id: 'clear_dialogue_before_scene_switch',
      title: '切场前清对白',
      description: '先用 dialog 收起对白框与说话人，再切换背景；避免上一句台词停留在新场景上。',
      commands: [
        '[dialog]',
        '[background image="bg_corridor" fadetime=0.4 block=true]',
      ],
      notes: [
        'dialog 无参数，等价于清空当前对白，不等待玩家输入。',
        'background 省略 block 时切换在后台推进，要等过渡完再继续必须写 block=true。',
      ],
      affectedFollowingBeats: true,
    ),
    CommandRecipe(
      id: 'scene_switch_inside_blocker',
      title: '遮罩内换景',
      description: '用纯色遮罩盖住画面后瞬切背景，再撤掉遮罩，让换景发生在观众看不到的时刻。',
      commands: [
        '[blocker r=0 g=0 b=0 a=1 fadetime=0.2 block=true]',
        '[background image="bg_night" fadetime=0]',
        '[dialog]',
        '[blocker a=0 fadetime=0.3 block=true]',
      ],
      notes: [
        'blocker 的 a 省略时保持 1（继续覆盖画面），撤除必须显式写 a=0。',
        '遮罩内的 background 用 fadetime=0 瞬切，避免在遮罩下仍看到交叉淡化。',
      ],
      affectedFollowingBeats: true,
    ),
    CommandRecipe(
      id: 'lower_bgm_keep_track',
      title: '保留原 BGM 只压低音量',
      description: '压低正在播放的背景音乐再继续对白，不换曲、不中断。',
      commands: [
        '[musicvolume volume=0.2 fadetime=0.5]',
      ],
      notes: [
        'musicvolume 只调整当前 music 通道，不会重新起播。',
        '不要写 playmusic 或 stopmusic，否则会换曲或中断当前音乐。',
        '省略 volume 时回到 1（满音量），对白结束后用 volume=1 恢复。',
      ],
    ),
    CommandRecipe(
      id: 'branch_and_merge',
      title: '分支选择后汇合',
      description: '用 decision 收集选项，predicate 只执行匹配的分支内容，最后用空 predicate 汇合。',
      commands: [
        '[decision options="继续;离开" values="1;2"]',
        '[predicate references="1"]',
        '[dialogue name="阿米娅" text="我们继续前进。"]',
        '[predicate references="2"]',
        '[dialogue name="阿米娅" text="那就先休整。"]',
        '[predicate]',
      ],
      notes: [
        'values 数量必须与 options 一致，否则校验报错。',
        '空 references 的 predicate 让所有分支重新汇合，后续内容对所有选项都执行。',
      ],
    ),
  ];
}

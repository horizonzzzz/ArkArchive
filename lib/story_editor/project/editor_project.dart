import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';

const maxAssetBytes = 32 * 1024 * 1024;
const maxProjectBytes =
    PlaybackSettings.defaultEditorAssetLimitMiB * 1024 * 1024;
const maxStoredAssetBytes =
    PlaybackSettings.maxEditorAssetLimitMiB * 1024 * 1024;

// 结构和脚本单独限制大小，Base64 膨胀不占用户的素材配额。
const maxDraftMetadataBytes = 96 * 1024 * 1024;
int portableFileLimit(int assetLimit) =>
    base64Size(assetLimit) + maxDraftMetadataBytes;

String assetLimitMessage(int limit) =>
    '作品素材超过 ${limit ~/ (1024 * 1024)} MiB 上限，请减少素材或在「缓存设置」中调整。';

const imageFormats = {
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
};
const audioFormats = {
  'mp3': 'audio/mpeg',
  'wav': 'audio/wav',
  'm4a': 'audio/mp4',
  'ogg': 'audio/ogg',
};

String newProjectId() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

class EditorAsset {
  EditorAsset._(
    this.key,
    this.name,
    this.extension,
    this.bytes,
    this.width,
    this.height,
  );

  factory EditorAsset.create(
    String name,
    Uint8List bytes, {
    int width = 0,
    int height = 0,
  }) {
    final extension = name.split('.').last.toLowerCase();
    if (bytes.isEmpty ||
        bytes.length > maxAssetBytes ||
        !{...imageFormats, ...audioFormats}.containsKey(extension) ||
        (imageFormats.containsKey(extension) &&
            (width <= 0 || height <= 0 || width > 8192 || height > 8192))) {
      throw const FormatException('素材格式、尺寸或体积不受支持');
    }
    final hash = sha256.convert(bytes);
    return EditorAsset._(
      'local_$hash',
      name,
      extension,
      bytes.asUnmodifiableView(),
      width,
      height,
    );
  }

  final String key, name, extension;
  final Uint8List bytes;
  final int width, height;
  bool get isImage => imageFormats.containsKey(extension);
  String get mime => (imageFormats[extension] ?? audioFormats[extension])!;
  Uri get uri => Uri(scheme: 'editor-asset', path: '/$key.$extension');

  Map<String, Object> toJson({bool inline = true}) => {
    'key': key,
    'name': name,
    'width': width,
    'height': height,
    if (inline) 'data': base64Encode(bytes),
  };
  static EditorAsset fromJson(Map<String, dynamic> json, {Uint8List? bytes}) {
    final asset = EditorAsset.create(
      json['name'] as String,
      bytes ?? base64Decode(json['data'] as String),
      width: json['width'] as int,
      height: json['height'] as int,
    );
    if (asset.key != json['key']) throw FormatException('素材校验失败：${asset.name}');
    return asset;
  }
}

class EditCommand {
  const EditCommand(this.tag, [this.args = const {}, this.raw]);
  final String tag;
  final Map<String, String> args;
  final String? raw;

  static final _rawCommands = Expando<List<StoryCommand>>();

  /// 供只读投影使用。无效原文保留在项目里，由编译和预览报告。
  StoryCommand? get parsedRaw {
    final source = raw;
    if (source == null) return null;
    final parsed = _rawCommands[this] ??= _parseRaw(source);
    return parsed.length == 1 ? parsed.single : null;
  }

  static List<StoryCommand> _parseRaw(String raw) {
    try {
      return StoryScript.parse(raw).commands;
    } on FormatException {
      return const [];
    }
  }

  String value(String key) => args[key] ?? '';

  /// 规范化参数表：移除值为空字符串的可选键，避免序列化输出 `afrom=""`、
  /// `scale=""` 等空值参数触发播放器运行时 `args.containsKey(...)` 误判。
  static Map<String, String> normalizeArgs(Map<String, String> args) {
    if (args.isEmpty) return const {};
    final cleaned = <String, String>{};
    for (final entry in args.entries) {
      if (entry.value.isNotEmpty) {
        cleaned[entry.key] = entry.value;
      }
    }
    return cleaned.isEmpty ? const {} : Map.unmodifiable(cleaned);
  }

  EditCommand withArgs(Map<String, String> changes) {
    final merged = {...args};
    for (final entry in changes.entries) {
      if (entry.value.isEmpty) {
        merged.remove(entry.key);
      } else {
        merged[entry.key] = entry.value;
      }
    }
    return EditCommand(tag, normalizeArgs(merged), raw);
  }

  static final _sources = Expando<String>();
  String get source =>
      raw ??
      (_sources[this] ??=
          '[$tag(${args.entries.where((e) => e.value.isNotEmpty).map((e) => '${e.key}=${_quote(e.value)}').join(', ')})]');

  static final _identifier = RegExp(r'^[a-zA-Z_][a-zA-Z_0-9]*$');

  StoryCommand _compile(String source, int line, String location) {
    if (raw == null &&
        _identifier.hasMatch(tag) &&
        args.keys.every(_identifier.hasMatch) &&
        !source.contains('\uFEFF')) {
      final normalized = Map<String, String>.unmodifiable({
        for (final entry in args.entries)
          if (entry.value.isNotEmpty) entry.key.toLowerCase(): entry.value,
      });
      final name = tag.toLowerCase();
      return StoryCommand(
        name,
        normalized,
        name == 'dialogue' ? normalized['text'] ?? '' : '',
        line,
        source,
      );
    }
    final parsed = StoryScript.parse(source).commands;
    if (parsed.length != 1) {
      throw FormatException('$location：每项必须对应一条脚本指令');
    }
    final c = parsed.single;
    return StoryCommand(c.tag, c.args, c.text, line + c.line - 1, c.raw);
  }

  static String _quote(String value) =>
      '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"').replaceAll('\r', r'\r').replaceAll('\n', r'\n').replaceAll('\t', r'\t')}"';

  factory EditCommand.fromScript(StoryCommand command) {
    final args = <String, String>{
      for (final entry in command.args.entries)
        if (entry.value.isNotEmpty) entry.key: entry.value,
    };
    if (command.tag == 'dialogue' && command.text.isNotEmpty) {
      args['text'] = command.text;
    }
    return editorFields.containsKey(command.tag) &&
            (command.tag == 'dialogue' || command.text.isEmpty)
        ? EditCommand(command.tag, normalizeArgs(args))
        : EditCommand(command.tag, const {}, command.raw);
  }
}

/// 校验问题；locatable 为 true 时携带可跳转的 (幕, 分镜, 指令) 位置。
class EditorIssue {
  const EditorIssue(
    this.message, {
    this.sceneIndex = -1,
    this.beatIndex = -1,
    this.commandIndex = -1,
  });

  final String message;
  final int sceneIndex, beatIndex, commandIndex;

  bool get locatable => sceneIndex >= 0 && beatIndex >= 0 && commandIndex >= 0;
}

/// 标记预设色键（用于分镜与指令标记）。
const editorMarkerColors = <String, int>{
  'amber': 0xFFE5A93B,
  'red': 0xFFE06C75,
  'cyan': 0xFF56B6C2,
  'green': 0xFF98C379,
  'purple': 0xFFC678DD,
};

/// 标记颜色的中文说明。
const editorMarkerLabels = <String, String>{
  'amber': '待核对',
  'red': '问题',
  'cyan': '重点',
  'green': '完成',
  'purple': '创意',
};

/// 分镜或幕的轻量标记（颜色键 + 可选备注）。
class EditorMarker {
  const EditorMarker({this.color = '', this.note = ''});

  final String color;
  final String note;

  bool get isEmpty => color.isEmpty && note.trim().isEmpty;
  bool get isNotEmpty => !isEmpty;

  EditorMarker copyWith({String? color, String? note}) =>
      EditorMarker(color: color ?? this.color, note: note ?? this.note);

  Map<String, Object> toJson() => {
    if (color.isNotEmpty) 'color': color,
    if (note.isNotEmpty) 'note': note,
  };

  static EditorMarker fromJson(Object? raw) {
    if (raw is! Map) return const EditorMarker();
    final color = raw['color'] is String ? raw['color'] as String : '';
    final note = raw['note'] is String ? raw['note'] as String : '';
    return EditorMarker(
      color: editorMarkerColors.containsKey(color) ? color : '',
      note: note.length > 200 ? note.substring(0, 200) : note,
    );
  }
}

/// 上次编辑位置，用于重新打开作品时恢复视口焦点。
class EditorPosition {
  const EditorPosition({this.scene = 0, this.beat = 0, this.command = -1});

  final int scene;
  final int beat;
  final int command;

  Map<String, Object> toJson() => {
    'scene': scene,
    'beat': beat,
    'command': command,
  };

  static EditorPosition? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final s = raw['scene'];
    final b = raw['beat'];
    final c = raw['command'];
    if (s is! int || b is! int || c is! int) return null;
    return EditorPosition(scene: s, beat: b, command: c);
  }
}

class _Duration {
  const _Duration(this.value);
  final double value;
}

class StoryBeat {
  const StoryBeat(
    this.title, [
    this.commands = const [],
    this.marker = const EditorMarker(),
  ]);
  final String title;
  final List<EditCommand> commands;
  final EditorMarker marker;

  StoryBeat copyWith({
    String? title,
    List<EditCommand>? commands,
    EditorMarker? marker,
  }) => StoryBeat(
    title ?? this.title,
    commands ?? this.commands,
    marker ?? this.marker,
  );

  /// 估算该分镜演出时长（秒），用于编排台、结构树与台本时间轴。
  static final _durations = Expando<_Duration>();
  double get estimatedSeconds => (_durations[this] ??= _Duration(
    commands.fold(0.0, (sum, c) => sum + estimateCommandSeconds(c)),
  )).value;

  /// 分镜内首句可读文案（对白/舞台文字），无则返回空字符串。
  String get leadLine {
    for (final c in commands) {
      if (c.tag == 'dialogue') {
        final text = c.value('text').trim();
        if (text.isNotEmpty) {
          final name = c.value('name').trim();
          return name.isEmpty ? text : '$name：$text';
        }
      } else if (c.tag == 'subtitle') {
        final text = c.value('text').trim();
        if (text.isNotEmpty) return text;
      }
    }
    return '';
  }

  bool get hasAudio => commands.any(
    (c) =>
        c.tag == 'playmusic' ||
        c.tag == 'playsound' ||
        c.tag == 'stopmusic' ||
        c.tag == 'stopsound' ||
        c.tag == 'musicvolume' ||
        c.tag == 'soundvolume',
  );

  bool get hasFx => commands.any(
    (c) =>
        c.tag == 'bgeffect' ||
        c.tag == 'effect' ||
        c.tag == 'blocker' ||
        c.tag == 'camerashake' ||
        c.tag == 'cameraeffect' ||
        c.tag == 'focusout' ||
        c.tag == 'focusparam' ||
        c.tag == 'curtain' ||
        c.tag == 'backgroundtween' ||
        c.tag == 'imagetween',
  );

  bool get hasBranch => commands.any(
    (c) => c.tag == 'decision' || c.tag == 'predicate' || c.tag == 'warp',
  );

  /// 仅与分镜视觉末态相关的轻量签名，用于编排台缩略图缓存去重。
  String get visualSignature {
    final buf = StringBuffer();
    for (final c in commands) {
      if (c.tag == 'background' ||
          c.tag == 'backgroundtween' ||
          c.tag == 'image' ||
          c.tag == 'imagetween' ||
          c.tag == 'charslot' ||
          c.tag == 'character' ||
          c.tag == 'charactercutin' ||
          c.tag == 'subtitle' ||
          c.tag == 'blocker' ||
          c.tag == 'cameraeffect' ||
          c.tag == 'focusout' ||
          c.tag == 'focusparam' ||
          c.tag == 'curtain' ||
          c.tag == 'dialogue') {
        buf
          ..write(c.tag)
          ..write(':')
          ..write(c.source)
          ..write('\n');
      }
    }
    return buf.toString();
  }
}

/// 估算单条指令播放耗时（秒）。
double estimateCommandSeconds(EditCommand c) {
  switch (c.tag) {
    case 'dialogue':
      final len = c.value('text').trim().length;
      return (1.6 + len * 0.08).clamp(1.6, 8.0);
    case 'subtitle':
      final text = c.value('text').trim();
      return text.isEmpty ? 0.3 : (1.5 + text.length * 0.08).clamp(1.5, 6.0);
    case 'delay':
      return (double.tryParse(c.value('time')) ?? 1.0).clamp(0.1, 30.0);
    case 'blocker':
    case 'background':
    case 'image':
    case 'bgeffect':
    case 'effect':
      final fade = double.tryParse(c.value('fadetime')) ?? 0;
      return c.value('block') == 'true' ? fade.clamp(0.0, 15.0) : 0.0;
    case 'cameraeffect':
    case 'charactercutin':
      final fade = double.tryParse(c.value('fadetime')) ?? 0.4;
      return c.value('block') == 'true' ? fade.clamp(0.0, 15.0) : 0.0;
    case 'curtain':
      final fade = double.tryParse(c.value('fadetime')) ?? 0.4;
      final delay = double.tryParse(c.value('delay')) ?? 0;
      return c.value('block') == 'true'
          ? (fade + (delay > 0 ? delay : 0)).clamp(0.0, 15.0)
          : 0.0;
    case 'camerashake':
      if (c.value('stop') == 'true') return 0.0;
      final dur = double.tryParse(c.value('duration')) ?? -1;
      return c.value('block') == 'true' && dur > 0 ? dur.clamp(0.0, 15.0) : 0.0;
    case 'focusout':
      final dur = double.tryParse(c.value('duration')) ?? 0;
      return c.value('block') == 'true' ? dur.clamp(0.0, 15.0) : 0.0;
    case 'backgroundtween':
    case 'imagetween':
      if (c.value('loop') == 'true') return 0.0;
      final dur = double.tryParse(c.value('duration')) ?? 0;
      return c.value('block') == 'true' ? dur.clamp(0.0, 15.0) : 0.0;
    case 'character':
      final fade = double.tryParse(c.value('fadetime')) ?? .15;
      return fade.clamp(0.0, 15.0);
    case 'charslot':
      final dur = double.tryParse(c.value('duration')) ?? 0;
      return c.value('isblock') == 'true' ? dur.clamp(0.0, 15.0) : 0.0;
    default:
      return 0.0;
  }
}

/// 将秒数格式化为简短时长（如 12s / 1m08s）。
String formatEstimatedDuration(double seconds) {
  final rounded = seconds.round();
  if (rounded < 60) return '${rounded}s';
  final m = rounded ~/ 60;
  final s = rounded % 60;
  return '${m}m${s.toString().padLeft(2, '0')}s';
}

class EditorScene {
  const EditorScene(
    this.title,
    this.beats, [
    this.marker = const EditorMarker(),
  ]);
  final String title;
  final List<StoryBeat> beats;
  final EditorMarker marker;

  EditorScene copyWith({
    String? title,
    List<StoryBeat>? beats,
    EditorMarker? marker,
  }) => EditorScene(
    title ?? this.title,
    beats ?? this.beats,
    marker ?? this.marker,
  );

  static final _durations = Expando<_Duration>();
  double get estimatedSeconds => (_durations[this] ??= _Duration(
    beats.fold(0.0, (sum, b) => sum + b.estimatedSeconds),
  )).value;
}

/// 剧本文本导入或官方派生时的分镜拆分策略。
enum ScriptSplitMode {
  /// 按段合并（默认推荐）：仅在场景切换、黑幕转场、分支节点或连续对白达到阈值时切分。
  paragraph,

  /// 按句精细：保留原有每句一镜逻辑，单幕上限 30 镜，适合精细对轨。
  sentence,
}

/// 作品内某个素材键的引用统计，供「批量替换素材」向导列出可替换对象。
class MaterialReference {
  const MaterialReference({
    required this.key,
    required this.type,
    required this.commandCount,
    required this.beatCount,
    required this.sceneCount,
  });
  final String key;
  final FieldType type;

  /// 引用该素材的指令数、分镜数与幕数。
  final int commandCount, beatCount, sceneCount;
}

/// 批量替换的预演结果：替换后的分镜数据与受影响范围。
class MaterialReplacePreview {
  const MaterialReplacePreview({
    required this.scenes,
    required this.commandCount,
    required this.beatCount,
    required this.sceneCount,
  });
  final List<EditorScene> scenes;
  final int commandCount, beatCount, sceneCount;

  bool get isEmpty => commandCount == 0;
}

class EditorProject {
  EditorProject({
    required this.id,
    required this.title,
    required this.scenes,
    this.assets = const {},
    this.prtsAssets = const {},
    DateTime? updatedAt,
    this.derivedFrom,
    this.deletedAt,
    this.lastPosition,
    this.recentMaterials = const [],
  }) : updatedAt = updatedAt ?? DateTime.now();
  factory EditorProject.create(String title) => EditorProject(
    id: newProjectId(),
    title: title,
    scenes: const [
      EditorScene('第一幕', [StoryBeat('分镜 1')]),
    ],
  );

  final Map<Uri, PrtsAsset> prtsAssets;
  static EditorProject example() => EditorProject.create('三镜对白示例').copyWith(
    scenes: const [
      EditorScene('初次会面', [
        StoryBeat('走廊相遇', [
          EditCommand('background', {'image': 'bg_corridor'}),
          EditCommand('dialogue', {'name': '阿米娅', 'text': '你终于到了。'}),
        ]),
        StoryBeat('确认来意', [
          EditCommand('dialogue', {'name': '博士', 'text': '这里是罗德岛吗？'}),
        ]),
        StoryBeat('开始行动', [
          EditCommand('dialogue', {'name': '阿米娅', 'text': '是的，欢迎回来。我们出发吧。'}),
        ]),
      ]),
    ],
  );

  final String id, title;
  final List<EditorScene> scenes;
  final Map<String, EditorAsset> assets;

  int get localAssetBytes =>
      assets.values.fold<int>(0, (total, asset) => total + asset.bytes.length);

  int get embeddedPrtsBytes => prtsAssets.values.fold<int>(
    0,
    (total, asset) => total + (asset.bytes?.length ?? 0),
  );

  int get assetBytes => localAssetBytes + embeddedPrtsBytes;

  /// 暂存素材转入作品时，同一个内容键只占用一次配额。
  int additionalAssetBytes(Map<String, EditorAsset> staged) => staged.values
      .where((asset) => !assets.containsKey(asset.key))
      .fold<int>(0, (total, asset) => total + asset.bytes.length);

  final DateTime updatedAt;
  final String? derivedFrom;

  /// 软删除时间；null 表示仍在作品列表中，非 null 表示移入「最近删除」。
  final DateTime? deletedAt;
  final EditorPosition? lastPosition;

  /// 本作品最近使用的素材键，供检查器下方的快速素材条直接填入或插入。
  /// 旧草稿没有该字段，反序列化时按空列表处理。
  final List<String> recentMaterials;

  late final double estimatedSeconds = scenes.fold(
    0.0,
    (sum, s) => sum + s.estimatedSeconds,
  );

  late final int beatCount = scenes.fold(0, (sum, s) => sum + s.beats.length);

  EditorProject copyWith({
    String? id,
    String? title,
    List<EditorScene>? scenes,
    Map<String, EditorAsset>? assets,
    Map<Uri, PrtsAsset>? prtsAssets,
    DateTime? updatedAt,
    String? derivedFrom,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    EditorPosition? lastPosition,
    List<String>? recentMaterials,
  }) => EditorProject(
    id: id ?? this.id,
    title: title ?? this.title,
    scenes: scenes ?? this.scenes,
    assets: assets ?? this.assets,
    prtsAssets: prtsAssets ?? this.prtsAssets,
    updatedAt: updatedAt ?? DateTime.now(),
    derivedFrom: derivedFrom ?? this.derivedFrom,
    deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
    lastPosition: lastPosition ?? this.lastPosition,
    recentMaterials: recentMaterials ?? this.recentMaterials,
  );

  EditorProject touch() => copyWith(updatedAt: DateTime.now());

  /// 校验作品并返回带位置的问题列表，供编辑器「前往」定位使用。
  List<EditorIssue> validateIssues() {
    final CompiledProject compiled;
    try {
      compiled = compile();
    } on FormatException catch (e) {
      return [EditorIssue(e.message.toString())];
    }
    // compile() 按 幕 → 分镜 → 指令 顺序展开，这里同步生成地址映射。
    final addresses = <(int, int, int)>[];
    for (final (s, scene) in scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        for (var i = 0; i < beat.commands.length; i++) {
          addresses.add((s, b, i));
        }
      }
    }
    assert(addresses.length == compiled.script.commands.length);
    EditorIssue issue(int index, String message) {
      final (s, b, c) = addresses[index];
      return EditorIssue(message, sceneIndex: s, beatIndex: b, commandIndex: c);
    }

    final issues = <EditorIssue>[];
    final labels = {
      for (final c in compiled.script.commands)
        if (c.tag == 'label' && c.value('name').trim().isNotEmpty)
          c.value('name'),
    };
    final seenLabels = <String>{};
    for (final (i, command) in compiled.script.commands.indexed) {
      final place = compiled.locations[i];
      if (command.tag == 'label') {
        final name = command.value('name').trim();
        if (name.isEmpty) {
          issues.add(issue(i, '$place：跳转标签缺少名称'));
        } else if (!seenLabels.add(name)) {
          issues.add(issue(i, '$place：存在重复的跳转标签：$name'));
        }
      }
      if (command.tag == 'warp') {
        final target = command.value('name');
        if (target.trim().isEmpty) {
          issues.add(issue(i, '$place：未填写跳转目标标签'));
        } else if (!labels.contains(target)) {
          issues.add(issue(i, '$place：跳转目标不存在：$target'));
        }
      }
      if (command.tag == 'decision') {
        final rawOptions = command.value('options');
        if (rawOptions.trim().isEmpty) {
          issues.add(issue(i, '$place：分支选项缺少选项文案'));
        } else {
          final opts = rawOptions.split(';');
          if (opts.any(
            (item) => item.replaceFirst(RegExp(r'^&'), '').trim().isEmpty,
          )) {
            issues.add(issue(i, '$place：分支选项包含空白选项'));
          }
          if (opts.length > 4) {
            issues.add(issue(i, '$place：分支选项超过 4 个，播放器不建议超过 4 项'));
          }
          final rawValues = command.value('values');
          final vals = rawValues.isEmpty
              ? const <String>[]
              : rawValues.split(';');
          if (vals.length != opts.length) {
            issues.add(issue(i, '$place：分支选项的文案数与选项值数不一致'));
          }
          final parsedVals = <int>[];
          var badValue = false;
          for (final item in vals) {
            final parsed = int.tryParse(item.trim());
            if (parsed == null || parsed <= 0) {
              badValue = true;
            } else {
              parsedVals.add(parsed);
            }
          }
          if (badValue) {
            issues.add(issue(i, '$place：分支选项的值应为正整数'));
          }
          if (parsedVals.toSet().length != parsedVals.length) {
            issues.add(issue(i, '$place：分支选项包含重复的选项值'));
          }
        }
      }
      if (command.tag == 'predicate') {
        final rawRefs = command.value('references').trim();
        if (rawRefs.isNotEmpty) {
          final validRefs = rawRefs.split(';').every((item) {
            final parsed = int.tryParse(item.trim());
            return parsed != null && parsed > 0;
          });
          if (!validRefs) {
            issues.add(issue(i, '$place：分支条件的选项值应为以分号分隔的正整数'));
          }
        }
      }
      if (command.tag == 'charactercutin') {
        if (command.value('widgetid').trim().isEmpty) {
          issues.add(issue(i, '$place：立绘切入缺少窗口 ID（widgetid）'));
        }
        final width = double.tryParse(command.value('width'));
        if (command.value('width').trim().isNotEmpty &&
            width != null &&
            width <= 0) {
          issues.add(issue(i, '$place：立绘切入宽度应大于 0'));
        }
        final zoom = double.tryParse(command.value('zoom'));
        if (command.value('zoom').trim().isNotEmpty &&
            zoom != null &&
            zoom <= 0) {
          issues.add(issue(i, '$place：立绘切入缩放应大于 0'));
        }
      }
      if (command.tag == 'charslot') {
        final hasAFrom = command.value('afrom').trim().isNotEmpty;
        final hasATo = command.value('ato').trim().isNotEmpty;
        if (hasAFrom != hasATo) {
          issues.add(issue(i, '$place：立绘透明度过渡需同时填写起始与目标不透明度'));
        }
        final bStart = double.tryParse(command.value('bstart'));
        final bEnd = double.tryParse(command.value('bend'));
        if (bStart != null && bStart >= 0 && (bEnd == null || bEnd <= 0)) {
          issues.add(issue(i, '$place：顶部黑化需将终点设为大于 0 才会生效'));
        }
        if (command.value('action').trim().toLowerCase() == 'zoom' &&
            command.value('scale').trim().isEmpty &&
            command.value('xscale').trim().isEmpty &&
            command.value('yscale').trim().isEmpty) {
          issues.add(issue(i, '$place：立绘缩放动作需填写缩放倍数'));
        }
      }
      if ((command.tag == 'backgroundtween' || command.tag == 'imagetween') &&
          command.flag('loop') &&
          command.flag('block')) {
        issues.add(issue(i, '$place：循环运镜与等待演出完成同时开启时，播放会忽略等待'));
      }
      if (command.tag == 'focusout' &&
          command.value('type') == 'cgitem' &&
          command.value('id').trim().isEmpty) {
        issues.add(issue(i, '$place：CG 道具景深模糊缺少道具 ID'));
      }
      if (command.tag == 'curtain' &&
          command.value('direction').trim().isNotEmpty) {
        final dir = int.tryParse(command.value('direction').trim());
        if (dir == null || dir < 0 || dir > 7) {
          issues.add(issue(i, '$place：幕布方向应为 0–7 或留空清除全部'));
        }
      }
      for (final field
          in editorFields[command.tag]?.$2 ?? const <EditorField>[]) {
        final value = command.value(field.key);
        if (value.isEmpty) {
          if (field.key == 'key' &&
              (field.type == FieldType.music ||
                  field.type == FieldType.sound)) {
            issues.add(issue(i, '$place：未选择${field.label}'));
          }
          continue;
        }
        if (field.isAsset && value.startsWith('local_')) {
          final asset = assets[value];
          if (asset == null) {
            issues.add(issue(i, '$place：本地素材缺失：$value'));
          } else if (field.isImage != asset.isImage) {
            issues.add(issue(i, '$place：素材类型与${field.label}不符'));
          }
        }
        if (field.key == 'posfrom' || field.key == 'posto') {
          final point = value.split(',').map(double.tryParse).toList();
          if (point.length != 2 || point.any((n) => n == null || !n.isFinite)) {
            issues.add(issue(i, '$place：${field.label}应为两个数字，以逗号分隔'));
          } else if (point[0]!.abs() > 1280 || point[1]!.abs() > 720) {
            issues.add(issue(i, '$place：${field.label}超出舞台范围'));
          }
        }
        if (field.key == 'poszoom') {
          final point = value.split(',').map(double.tryParse).toList();
          if (point.length != 2 || point.any((n) => n == null || !n.isFinite)) {
            issues.add(issue(i, '$place：${field.label}应为两个数字，以逗号分隔'));
          }
        }
        if (field.type != FieldType.number) continue;
        final n = double.tryParse(value);
        if (n == null || !n.isFinite) {
          issues.add(issue(i, '$place：${field.label}不是有效数字'));
        } else if ((field.key == 'x' || field.key == 'y') &&
            (n.abs() > (field.key == 'x' ? 1280 : 720) ||
                (command.tag == 'subtitle' && n < 0))) {
          issues.add(issue(i, '$place：${field.label}超出舞台范围'));
        }
      }
    }
    // 按消息 + 位置去重并保持顺序：同名分镜会产生相同消息但不同地址，
    // 仅按消息去重会丢掉前一个问题的「前往」定位。
    return [
      for (final entry in {
        for (final item in issues)
          '${item.sceneIndex}:${item.beatIndex}:${item.commandIndex}'
                  '\u0001${item.message}':
              item,
      }.values)
        entry,
    ];
  }

  List<String> validate() => [
    for (final item in validateIssues()) item.message,
  ];

  /// 立绘键的「基础键」：去掉 `#1`、`@2`、`$3` 等差分后缀。
  static String materialBase(String key) =>
      key.trim().toLowerCase().split(_materialSuffix).first;

  static final _materialSuffix = RegExp(r'[#@$]');

  /// 立绘键的差分后缀（含起始符号），无后缀返回空字符串。
  static String materialSuffix(String key) {
    final trimmed = key.trim();
    final index = trimmed.indexOf(_materialSuffix);
    return index < 0 ? '' : trimmed.substring(index);
  }

  /// 统计作品内所有素材字段的引用，按（字段类型, 键）聚合。
  List<MaterialReference> referencedMaterials() {
    final commands = <(FieldType, String), int>{};
    final beats = <(FieldType, String), Set<int>>{};
    final sceneIds = <(FieldType, String), Set<int>>{};
    for (final (s, scene) in scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        for (final command in beat.commands) {
          for (final field
              in editorFields[command.tag]?.$2 ?? const <EditorField>[]) {
            if (!field.isAsset) continue;
            final value = command.value(field.key).trim();
            if (value.isEmpty) continue;
            final id = (field.type, value);
            commands[id] = (commands[id] ?? 0) + 1;
            (beats[id] ??= <int>{}).add(b);
            (sceneIds[id] ??= <int>{}).add(s);
          }
        }
      }
    }
    return [
      for (final entry in commands.entries)
        MaterialReference(
          key: entry.key.$2,
          type: entry.key.$1,
          commandCount: entry.value,
          beatCount: beats[entry.key]!.length,
          sceneCount: sceneIds[entry.key]!.length,
        ),
    ];
  }

  /// 预演把 [from] 替换为 [to] 的结果，不修改作品。
  ///
  /// [characterBase] 为 true 时按基础键整体替换立绘，并保留原差分后缀；
  /// 若 [knownCharacters] 非空且新基础键缺少该差分，则回退到新角色的默认表情。
  MaterialReplacePreview previewMaterialReplace({
    required String from,
    required String to,
    bool characterBase = false,
    Set<String> knownCharacters = const {},
    FieldType? type,
  }) {
    final target = to.trim();
    final source = characterBase
        ? materialBase(from)
        : from.trim().toLowerCase();
    final known = knownCharacters
        .map((key) => key.trim().toLowerCase())
        .toSet();
    String? map(String value) {
      final trimmed = value.trim();
      if (!characterBase) {
        return trimmed.toLowerCase() == source ? target : null;
      }
      if (materialBase(trimmed) != source) return null;
      final suffix = materialSuffix(trimmed);
      final candidate = '$target$suffix';
      if (suffix.isEmpty ||
          known.isEmpty ||
          known.contains(candidate.toLowerCase())) {
        return candidate;
      }
      return target;
    }

    final scenesNext = <EditorScene>[];
    var commands = 0;
    final changedBeats = <String>{};
    final changedScenes = <int>{};
    for (final (s, scene) in scenes.indexed) {
      final beatsNext = <StoryBeat>[];
      for (final beat in scene.beats) {
        final commandsNext = <EditCommand>[];
        var beatChanged = false;
        for (final command in beat.commands) {
          final changes = <String, String>{};
          for (final field
              in editorFields[command.tag]?.$2 ?? const <EditorField>[]) {
            if (!field.isAsset) continue;
            if (type != null && field.type != type) continue;
            final next = map(command.value(field.key));
            if (next != null) changes[field.key] = next;
          }
          if (changes.isEmpty) {
            commandsNext.add(command);
          } else {
            commandsNext.add(command.withArgs(changes));
            commands++;
            beatChanged = true;
            changedScenes.add(s);
          }
        }
        if (beatChanged) {
          changedBeats.add('$s:${beatsNext.length}');
        }
        beatsNext.add(
          beatChanged ? beat.copyWith(commands: commandsNext) : beat,
        );
      }
      scenesNext.add(scene.copyWith(beats: beatsNext));
    }
    return MaterialReplacePreview(
      scenes: List.unmodifiable(scenesNext),
      commandCount: commands,
      beatCount: changedBeats.length,
      sceneCount: changedScenes.length,
    );
  }

  /// 一次事务提交预演结果：新场景 + 可选替换后的素材表。
  EditorProject applyMaterialReplace(
    MaterialReplacePreview preview, {
    Map<String, EditorAsset>? assets,
  }) => preview.isEmpty && assets == null
      ? this
      : copyWith(scenes: preview.scenes, assets: assets);

  late final _compilation = _tryCompile();

  CompiledProject compile() => switch (_compilation) {
    final CompiledProject compiled => compiled,
    final FormatException error => throw error,
    _ => throw StateError('编译结果无效'),
  };

  Object _tryCompile() {
    try {
      return _compile();
    } on FormatException catch (error) {
      return error;
    }
  }

  CompiledProject _compile() {
    final source = StringBuffer();
    final commands = <StoryCommand>[];
    final ranges = <(int, int), (int, int)>{};
    final locations = <String>[];
    var line = 1;
    for (final (s, scene) in scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        final start = commands.length;
        for (final (i, command) in beat.commands.indexed) {
          final location = '${scene.title} / ${beat.title} / 指令 ${i + 1}';
          final raw = command.source;
          commands.add(command._compile(raw, line, location));
          locations.add(location);
          source.writeln(raw);
          line += command.raw == null && !raw.contains(RegExp(r'[\r\n]'))
              ? 1
              : const LineSplitter().convert(raw).length;
        }
        ranges[(s, b)] = (start, commands.length);
      }
    }
    return CompiledProject(
      source.toString(),
      StoryScript(List.unmodifiable(commands)),
      Map.unmodifiable(ranges),
      List.unmodifiable(locations),
    );
  }

  Map<String, Object> toJson({
    bool inlineAssets = true,
    Iterable<PrtsAsset>? prtsManifest,
    bool embedPrts = false,
  }) => {
    'version': 1,
    if (!inlineAssets) 'draftAssets': 1,
    'id': id,
    'title': title,
    'scenes': [
      for (final s in scenes)
        {
          'title': s.title,
          if (s.marker.isNotEmpty) 'marker': s.marker.toJson(),
          'beats': [
            for (final b in s.beats)
              {
                'title': b.title,
                if (b.marker.isNotEmpty) 'marker': b.marker.toJson(),
                'commands': [for (final c in b.commands) c.source],
              },
          ],
        },
    ],
    'assets': [
      for (final asset in assets.values) asset.toJson(inline: inlineAssets),
    ],
    'prtsAssets': [
      for (final asset
          in inlineAssets
              ? (prtsManifest ?? prtsAssets.values)
              : prtsAssets.values.where((asset) => asset.bytes != null))
        asset.toJson(
          inline: inlineAssets && embedPrts,
          includeDigest: !inlineAssets || embedPrts,
        ),
    ],
    'updatedAt': updatedAt.toIso8601String(),
    // ignore: use_null_aware_elements
    if (derivedFrom != null) 'derivedFrom': derivedFrom!,
    // ignore: use_null_aware_elements
    if (deletedAt != null) 'deletedAt': deletedAt!.toIso8601String(),
    // ignore: use_null_aware_elements
    if (lastPosition != null) 'lastPosition': lastPosition!.toJson(),
    if (recentMaterials.isNotEmpty) 'recentMaterials': recentMaterials,
  };

  /// 只计算 Base64 长度，避免助手每次检查都复制整部作品的素材。
  int portableSize() {
    final data = copyWith(assets: const {}, updatedAt: updatedAt).toJson();
    data['assets'] = [
      for (final asset in assets.values)
        {...asset.toJson(inline: false), 'data': ''},
    ];
    data['script'] = compile().source;
    return utf8.encode(jsonEncode(data)).length +
        assets.values.fold<int>(
          0,
          (total, asset) => total + base64Size(asset.bytes.length),
        );
  }

  Uint8List export({
    Iterable<PrtsAsset>? prtsManifest,
    bool embedPrts = false,
    int assetLimit = maxProjectBytes,
  }) {
    final embeddedBytes = embedPrts
        ? (prtsManifest ?? prtsAssets.values).fold<int>(
            0,
            (sum, asset) => sum + (asset.bytes?.length ?? 0),
          )
        : 0;
    if (localAssetBytes + embeddedBytes > assetLimit) {
      throw FormatException(assetLimitMessage(assetLimit));
    }
    final bytes = utf8.encode(
      jsonEncode({
        ...toJson(prtsManifest: prtsManifest, embedPrts: embedPrts),
        'script': compile().source,
      }),
    );
    if (bytes.length > portableFileLimit(assetLimit)) {
      throw const FormatException('作品文件过大，请减少素材或精简剧本');
    }
    return bytes;
  }

  static Iterable<Map<String, dynamic>> _prtsEntries(
    Map<String, dynamic> data,
  ) sync* {
    final entries = data['prtsAssets'] ?? const [];
    if (entries is! List) throw const FormatException('PRTS 素材列表无效');
    for (final entry in entries) {
      if (entry is! Map<String, dynamic>) {
        throw const FormatException('PRTS 素材结构无效');
      }
      yield entry;
    }
  }

  Uint8List encodeDraft({int assetLimit = maxProjectBytes}) {
    final bytes = utf8.encode(jsonEncode(toJson(inlineAssets: false)));
    validateDraftSize(metadataBytes: bytes.length, assetLimit: assetLimit);
    return bytes;
  }

  void validateDraftSize({
    required int metadataBytes,
    int assetLimit = maxProjectBytes,
  }) => validateDraftByteSizes(
    metadataBytes: metadataBytes,
    assetLimit: assetLimit,
    assetBytes: [
      for (final asset in assets.values) asset.bytes.length,
      for (final asset in prtsAssets.values)
        if (asset.bytes != null) asset.bytes!.length,
    ],
  );

  static void validateDraftByteSizes({
    required int metadataBytes,
    required Iterable<int> assetBytes,
    int assetLimit = maxProjectBytes,
  }) {
    if (metadataBytes > maxDraftMetadataBytes) {
      throw const FormatException('草稿结构超过 96 MiB');
    }
    var total = 0;
    for (final size in assetBytes) {
      total = _addDraftAssetBytes(total, size, assetLimit);
    }
  }

  static int _addDraftAssetBytes(int total, int size, int limit) {
    if (size > maxAssetBytes) {
      throw const FormatException('单项素材超过 32 MiB');
    }
    if (total + size > limit) throw FormatException(assetLimitMessage(limit));
    return total + size;
  }

  static final _assetKey = RegExp(r'^local_[a-f0-9]{64}$');

  static Future<EditorProject> decodeDraft(
    Uint8List bytes,
    Future<Uint8List?> Function(String key) loadAsset, {
    int assetLimit = maxProjectBytes,
  }) async {
    if (bytes.length > maxDraftMetadataBytes) {
      throw const FormatException('草稿结构超过 96 MiB');
    }
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map<String, dynamic> || data['draftAssets'] != 1) {
      return decode(bytes, assetLimit: assetLimit);
    }
    final draftId = data['id'];
    if (draftId is! String || !RegExp(r'^[a-f0-9]{32}$').hasMatch(draftId)) {
      throw const FormatException('草稿标识无效');
    }
    final assets = data['assets'];
    if (assets is! List) throw const FormatException('草稿素材列表无效');
    final blobs = <String, Uint8List>{};
    var totalBytes = 0;
    for (final value in assets) {
      if (value is! Map<String, dynamic>) {
        throw const FormatException('草稿素材结构无效');
      }
      final key = value['key'];
      if (key is! String || !_assetKey.hasMatch(key)) {
        throw const FormatException('草稿素材标识无效');
      }
      final blob = await loadAsset('$draftId/$key');
      if (blob == null) {
        throw FormatException('草稿素材缺失或超过体积限制：$key');
      }
      totalBytes = _addDraftAssetBytes(totalBytes, blob.length, assetLimit);
      blobs[key] = blob;
    }
    final seen = <String>{};
    for (final entry in _prtsEntries(data)) {
      final key = PrtsAsset.keyFor(PrtsAsset.parseUri(entry['uri']));
      if (!seen.add(key) ||
          entry.containsKey('data') ||
          entry['sha256'] is! String) {
        throw const FormatException('草稿 PRTS 素材登记无效');
      }
      final blob = await loadAsset('$draftId/$key');
      if (blob == null) {
        throw FormatException('草稿素材缺失或超过体积限制：$key');
      }
      totalBytes = _addDraftAssetBytes(totalBytes, blob.length, assetLimit);
      blobs[key] = blob;
    }
    return _decodeJson(data, blobs: blobs, assetLimit: assetLimit);
  }

  static EditorProject decode(
    Uint8List bytes, {
    int assetLimit = maxProjectBytes,
  }) {
    if (bytes.length > portableFileLimit(assetLimit)) {
      throw const FormatException('作品文件过大，请检查素材上限和剧本大小');
    }
    final data = jsonDecode(utf8.decode(bytes));
    if (data is! Map<String, dynamic>) {
      throw const FormatException('作品文件结构无效');
    }
    return _decodeJson(data, assetLimit: assetLimit);
  }

  static EditorProject _decodeJson(
    Map<String, dynamic> data, {
    required int assetLimit,
    Map<String, Uint8List> blobs = const {},
  }) {
    try {
      if (data['version'] != 1) throw const FormatException('不支持的作品版本');
      final id = data['id'] as String;
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
        throw const FormatException('作品标识无效');
      }
      var total = 0;
      final assets = <String, EditorAsset>{};
      for (final value in data['assets'] as List) {
        final assetData = value as Map<String, dynamic>;
        final asset = EditorAsset.fromJson(
          assetData,
          bytes: blobs[assetData['key']],
        );
        if (assets.containsKey(asset.key)) {
          throw const FormatException('作品包含重复素材');
        }
        total = _addDraftAssetBytes(total, asset.bytes.length, assetLimit);
        assets[asset.key] = asset;
      }
      final prtsAssets = <Uri, PrtsAsset>{};
      for (final entry in _prtsEntries(data)) {
        final uri = PrtsAsset.parseUri(entry['uri']);
        final asset = PrtsAsset.fromJson(
          entry,
          bytes: blobs[PrtsAsset.keyFor(uri)],
          draft: data['draftAssets'] == 1,
        );
        if (prtsAssets.containsKey(uri)) {
          throw const FormatException('作品包含重复 PRTS 素材');
        }
        total = _addDraftAssetBytes(
          total,
          asset.bytes?.length ?? 0,
          assetLimit,
        );
        prtsAssets[uri] = asset;
      }
      String title(dynamic value, {bool allowEmpty = false}) {
        if (value is! String ||
            (!allowEmpty && value.trim().isEmpty) ||
            value.length > 120) {
          throw const FormatException('标题无效');
        }
        return value;
      }

      final scenes = <EditorScene>[];
      for (final scene in data['scenes'] as List) {
        final beats = <StoryBeat>[];
        for (final beat in scene['beats'] as List) {
          final commands = <EditCommand>[];
          for (final raw in beat['commands'] as List) {
            final parsed = StoryScript.parse(raw as String).commands;
            if (parsed.length != 1 || parsed.single.raw != raw) {
              throw const FormatException('分镜指令格式无效');
            }
            commands.add(EditCommand.fromScript(parsed.single));
          }
          beats.add(
            StoryBeat(
              title(beat['title'], allowEmpty: true),
              commands,
              EditorMarker.fromJson(beat['marker']),
            ),
          );
        }
        if (beats.isEmpty) throw const FormatException('每一幕至少需要一个分镜');
        scenes.add(
          EditorScene(
            title(scene['title']),
            beats,
            EditorMarker.fromJson(scene['marker']),
          ),
        );
      }
      if (scenes.isEmpty) throw const FormatException('作品至少需要一幕');
      return EditorProject(
        id: id,
        title: title(data['title']),
        scenes: scenes,
        assets: assets,
        prtsAssets: prtsAssets,
        updatedAt: DateTime.tryParse(data['updatedAt'] as String? ?? ''),
        derivedFrom: data['derivedFrom'] as String?,
        deletedAt: DateTime.tryParse(data['deletedAt'] as String? ?? ''),
        lastPosition: EditorPosition.fromJson(data['lastPosition']),
        recentMaterials: [
          for (final value in data['recentMaterials'] as List? ?? const [])
            if (value is String && value.trim().isNotEmpty) value,
        ],
      );
    } on TypeError {
      throw const FormatException('作品文件结构无效');
    }
  }

  static const int _paragraphDialogueThreshold = 6;
  static const int _paragraphSceneBeatLimit = 60;
  static const int _sentenceSceneBeatLimit = 30;

  static bool _isDialogueBreak(StoryCommand command) =>
      const {'dialogue', 'aside', 'subtitle'}.contains(command.tag) ||
      (command.tag == 'dialog' &&
          (command.text.trim().isNotEmpty ||
              command.value('name').trim().isNotEmpty));

  static bool _isFullBlackBlocker(String tag, Map<String, String> args) {
    if (tag != 'blocker') return false;
    final a = double.tryParse(args['a'] ?? '');
    if (a == null || a < 1) return false;
    bool isZeroOrEmpty(String? raw) {
      if (raw == null || raw.trim().isEmpty) return true;
      final value = double.tryParse(raw);
      return value != null && value == 0;
    }

    return isZeroOrEmpty(args['r']) &&
        isZeroOrEmpty(args['g']) &&
        isZeroOrEmpty(args['b']);
  }

  static EditorProject fromScript(
    String title,
    StoryScript script, {
    ScriptSplitMode splitMode = ScriptSplitMode.paragraph,
    EditorMaterialIndex? materialIndex,
  }) {
    final isParagraph = splitMode == ScriptSplitMode.paragraph;
    final maxBeatsPerScene = isParagraph
        ? _paragraphSceneBeatLimit
        : _sentenceSceneBeatLimit;
    final beats = <StoryBeat>[];
    final scenes = <EditorScene>[];
    var commands = <EditCommand>[];
    var dialogueCount = 0;
    String? background;
    String? activeImage;
    String? sceneSubtitle;

    String short(String value, [int length = 14]) =>
        value.length <= length ? value : '${value.substring(0, length)}…';
    String clampTitle(String value) =>
        value.length <= 120 ? value : '${value.substring(0, 119)}…';
    String describeVisualKey(FieldType type, String key) {
      if (materialIndex != null && key.trim().isNotEmpty) {
        final label = materialIndex
            .describe(type: type, key: key)
            .label
            .trim();
        if (label.isNotEmpty) return label;
      }
      return key;
    }

    String beatTitle(List<EditCommand> items) {
      final option = items.where((c) => c.tag == 'decision').firstOrNull;
      if (option != null) {
        final rawOptions =
            option.args['options'] ??
            option.args['option'] ??
            option.args['name'] ??
            '';
        final firstOption = rawOptions
            .split(';')
            .first
            .replaceFirst(RegExp(r'^&'), '')
            .trim();
        return clampTitle(
          '选项 · ${firstOption.isEmpty ? '分支' : short(firstOption)}',
        );
      }
      final dialogue = items
          .where(
            (c) =>
                const {'dialogue', 'dialog', 'aside'}.contains(c.tag) &&
                ((c.args['text'] ?? '').trim().isNotEmpty ||
                    (c.args['name'] ?? '').trim().isNotEmpty),
          )
          .firstOrNull;
      if (dialogue != null) {
        final text = dialogue.args['text'] ?? dialogue.args['name'] ?? '';
        final speaker = dialogue.args['name'] ?? '';
        return clampTitle(
          '${speaker.isEmpty || dialogue.tag == 'aside' ? '' : '$speaker：'}${short(text)}',
        );
      }
      final subtitle = items.where((c) => c.tag == 'subtitle').firstOrNull;
      if (subtitle != null) {
        return clampTitle('字幕 · ${short(subtitle.args['text'] ?? '')}');
      }
      final scene = items
          .where((c) => c.tag == 'background' || c.tag == 'image')
          .firstOrNull;
      if (scene != null) {
        final imageKey = scene.args['image'] ?? '';
        final label = describeVisualKey(
          scene.tag == 'image' ? FieldType.cg : FieldType.background,
          imageKey,
        );
        return clampTitle('场景 · $label');
      }
      final first = items.first;
      return clampTitle(
        '动作 · ${rawTagNames[first.tag] ?? editorFields[first.tag]?.$1 ?? first.tag}',
      );
    }

    void flushScene() {
      if (beats.isEmpty) return;
      final title = '第 ${scenes.length + 1} 幕';
      scenes.add(
        EditorScene(
          clampTitle(sceneSubtitle == null ? title : '$title · $sceneSubtitle'),
          List.unmodifiable(beats),
        ),
      );
      beats.clear();
      sceneSubtitle = null;
    }

    void flush() {
      if (commands.isEmpty) return;
      beats.add(StoryBeat(beatTitle(commands), commands));
      commands = [];
      dialogueCount = 0;
      if (beats.length >= maxBeatsPerScene) flushScene();
    }

    for (final command in script.commands) {
      final nextBackground = command.tag == 'background'
          ? command.value('image').trim()
          : '';
      final changedBackground =
          nextBackground.isNotEmpty &&
          background != null &&
          nextBackground != background;
      final isImage = command.tag == 'image';
      final nextImage = isImage ? command.value('image').trim() : '';
      final changedImage =
          isImage &&
          nextImage.isNotEmpty &&
          nextImage != activeImage;
      final blackTransition = commands.any(
        (c) => _isFullBlackBlocker(c.tag, c.args),
      );
      final incomingBlack = _isFullBlackBlocker(command.tag, command.args);

      if (command.tag == 'label' && command.value('name').trim().isNotEmpty) {
        flush();
        flushScene();
        sceneSubtitle = command.value('name').trim();
      } else if (changedBackground && blackTransition && commands.isNotEmpty) {
        flush();
        flushScene();
      } else if (isParagraph) {
        if (changedBackground) {
          flush();
        } else if (changedImage && commands.isNotEmpty) {
          flush();
        } else if (incomingBlack && dialogueCount > 0) {
          flush();
        } else if (command.tag == 'decision' && dialogueCount > 0) {
          flush();
        }
      } else if (changedBackground && beats.length >= 8 && commands.isEmpty) {
        flushScene();
      }

      if (nextBackground.isNotEmpty) {
        background = nextBackground;
        sceneSubtitle ??= describeVisualKey(
          FieldType.background,
          nextBackground,
        );
      }
      if (isImage) {
        activeImage = nextImage.isEmpty ? null : nextImage;
      }

      commands.add(EditCommand.fromScript(command));

      if (isParagraph) {
        if (command.tag == 'decision') {
          flush();
        } else if (_isDialogueBreak(command)) {
          dialogueCount++;
          if (dialogueCount >= _paragraphDialogueThreshold) {
            flush();
          }
        }
      } else {
        if (const [
          'dialogue',
          'dialog',
          'aside',
          'subtitle',
          'decision',
        ].contains(command.tag)) {
          flush();
        }
      }
    }
    flush();
    flushScene();
    if (scenes.isEmpty) {
      scenes.add(const EditorScene('第 1 幕', [StoryBeat('空分镜')]));
    }
    return EditorProject.create(title)
        .copyWith(scenes: List.unmodifiable(scenes));
  }
}

class CompiledProject {
  const CompiledProject(this.source, this.script, this.ranges, this.locations);
  final String source;
  final StoryScript script;
  final Map<(int, int), (int, int)> ranges;
  final List<String> locations;
}

enum FieldType {
  text,
  multiline,
  number,
  toggle,
  background,
  cg,
  character,
  music,
  sound,
  fx,
  choice,
}

class EditorField {
  const EditorField(
    this.key,
    this.label, [
    this.type = FieldType.text,
    this.initial = '',
    this.options = const {},
  ]);
  final String key, label, initial;
  final FieldType type;
  final Map<String, String> options;
  bool get isImage => const {
    FieldType.background,
    FieldType.cg,
    FieldType.character,
  }.contains(type);
  bool get isAsset =>
      isImage || type == FieldType.music || type == FieldType.sound;
}

const _adapt = EditorField('screenadapt', '画面适配', FieldType.choice, '', {
  'coverall': '铺满',
  'showall': '完整显示',
  'fill': '拉伸',
  '': '原始尺寸',
});
const _x = EditorField('x', 'X', FieldType.number, '0');
const _y = EditorField('y', 'Y', FieldType.number, '0');
const _xScale = EditorField('xscale', '水平缩放（默认 1）', FieldType.number);
const _yScale = EditorField('yscale', '垂直缩放（默认 1）', FieldType.number);
const _fade = EditorField('fadetime', '淡入淡出（秒）', FieldType.number, '0');
const _volume = EditorField('volume', '音量（0–1）', FieldType.number, '1');
const _block = EditorField('block', '等待演出完成', FieldType.toggle, 'false');
const _slot = EditorField('slot', '站位', FieldType.choice, 'm', {
  'l': '左',
  'm': '中',
  'r': '右',
});
const _fx = [
  EditorField('name', '特效（留空清除）', FieldType.fx),
  EditorField('layer', '图层（清除时留空=全部）', FieldType.number, '0'),
  _x,
  _y,
  EditorField('roz', '平面旋转（度）', FieldType.number, '0'),
  EditorField('rox', 'X 轴旋转（度）', FieldType.number, '0'),
  EditorField('roy', 'Y 轴旋转（度）', FieldType.number, '0'),
  EditorField('flip', '镜像', FieldType.choice, '0', {
    '0': '不翻转',
    '1': '水平',
    '2': '垂直',
    '3': '水平和垂直',
  }),
  EditorField('delay', '延迟（秒）', FieldType.number, '0'),
  EditorField('fade', '渐变', FieldType.toggle, 'false'),
  _fade,
  _block,
];

const _easeOptions = <String, String>{
  'OutQuad': 'OutQuad（缓出）',
  'Linear': 'Linear（匀速）',
  'InQuad': 'InQuad（缓入）',
  'InOutQuad': 'InOutQuad（缓入缓出）',
  'OutCubic': 'OutCubic（强缓出）',
  'InCubic': 'InCubic（强缓入）',
  'InOutCubic': 'InOutCubic（强缓入缓出）',
  'OutSine': 'OutSine（柔和缓出）',
  'InSine': 'InSine（柔和缓入）',
  'InOutSine': 'InOutSine（柔和缓入缓出）',
  'OutQuart': 'OutQuart',
  'InQuart': 'InQuart',
  'InOutQuart': 'InOutQuart',
  'OutQuint': 'OutQuint',
  'InQuint': 'InQuint',
  'InOutQuint': 'InOutQuint',
  'OutExpo': 'OutExpo',
  'InExpo': 'InExpo',
  'InOutExpo': 'InOutExpo',
  'OutCirc': 'OutCirc',
  'InCirc': 'InCirc',
  'InOutCirc': 'InOutCirc',
  'OutBack': 'OutBack（回弹缓出）',
  'InBack': 'InBack（回弹缓入）',
  'OutBounce': 'OutBounce（弹跳缓出）',
  'InBounce': 'InBounce',
  'InOutBounce': 'InOutBounce',
  'Flash': 'Flash',
  'InFlash': 'InFlash',
  'OutFlash': 'OutFlash',
  'InOutFlash': 'InOutFlash',
};
const _tweenFields = [
  EditorField('xto', '终点 X', FieldType.number),
  EditorField('yto', '终点 Y', FieldType.number),
  EditorField('xscaleto', '目标水平缩放', FieldType.number),
  EditorField('yscaleto', '目标垂直缩放', FieldType.number),
  EditorField('xfrom', '起点 X（可选）', FieldType.number),
  EditorField('yfrom', '起点 Y（可选）', FieldType.number),
  EditorField('xscalefrom', '起始水平缩放（可选）', FieldType.number),
  EditorField('yscalefrom', '起始垂直缩放（可选）', FieldType.number),
  EditorField('duration', '时长（秒）', FieldType.number, '1'),
  EditorField('ease', '缓动曲线', FieldType.choice, 'OutQuad', _easeOptions),
  EditorField('loop', '循环播放', FieldType.toggle, 'false'),
  _block,
];

const _fadeStyleOptions = <String, String>{
  'fade': '淡入淡出',
  'horiz_expand_center': '水平居中展开',
  'horiz_expand_left2right': '从左向右展开',
  'horiz_expand_right2left': '从右向左展开',
  'vert_expand_center': '垂直居中展开',
  'vert_expand_top2bottom': '从上向下展开',
  'vert_expand_bottom2top': '从下向上展开',
};

const rawTagNames = <String, String>{
  'showitem': '展示道具',
  'hideitem': '隐藏道具',
  'sticker': '浮层文字',
  'interlude': '幕间转场',
};

/// 供指令选择器展示与检索的创作者中文说明（8–16 字，P0-4a）。
const editorCommandDescriptions = <String, String>{
  'dialogue': '在对话框显示角色名与台词文本',
  'dialog': '隐藏当前对话框与说话人信息',
  'background': '切换或清除当前场景背景图',
  'image': '显示或清除剧情插图与全屏 CG',
  'character': '兼容旧版的双人立绘显示指令',
  'charslot': '在左/中/右位置显示或更新立绘',
  'charactercutin': '弹出局部特写窗口展示角色立绘',
  'subtitle': '在画面指定坐标显示无框文字',
  'playmusic': '播放背景音乐，支持前奏与淡入',
  'stopmusic': '淡出并停止当前播放的背景音乐',
  'musicvolume': '平滑调整当前背景音乐的音量',
  'playsound': '按声道播放一次或循环音效',
  'stopsound': '停止指定声道或全部播放中音效',
  'soundvolume': '平滑调整指定声道音效的音量',
  'delay': '暂停推进指定秒数后继续演出',
  'decision': '弹出选项按钮决定后续剧情走向',
  'predicate': '限定后续内容仅在特定选项执行',
  'label': '标记当前位置供跳转指令定位',
  'warp': '直接跳转到指定名称的标签位置',
  'blocker': '用纯色幕布覆盖画面或执行转场',
  'backgroundtween': '对背景执行位移、缩放或旋转动画',
  'imagetween': '对插图执行位移、缩放或旋转动画',
  'cameraeffect': '为画面叠加灰度或反色镜头滤镜',
  'camerashake': '摇晃画面表现冲击或爆炸效果',
  'focusout': '平滑模糊背景、立绘或插图图层',
  'focusparam': '设置景深失焦时的模糊与滤镜样式',
  'curtain': '从指定方向推入宽幅遮挡幕布',
  'bgeffect': '持续播放粒子或氛围背景特效',
  'effect': '触发一次闪光、斩击等瞬间特效',
};

/// 指令名称的拼音首字母索引（零依赖本地检索，P0-4a）。
const editorCommandPinyin = <String, String>{
  'dialogue': 'db',
  'dialog': 'qcdbk',
  'background': 'bj',
  'image': 'ctcg',
  'character': 'lhjbsrzl',
  'charslot': 'lh',
  'charactercutin': 'lhqr',
  'subtitle': 'wtwz',
  'playmusic': 'bfbgm',
  'stopmusic': 'tzbgm',
  'musicvolume': 'tzbgmyl',
  'playsound': 'bfyx',
  'stopsound': 'tzyx',
  'soundvolume': 'tzyxyl',
  'delay': 'dd',
  'decision': 'fzxx',
  'predicate': 'fztj',
  'label': 'tzbq',
  'warp': 'tzzbq',
  'blocker': 'zz',
  'backgroundtween': 'bjyj',
  'imagetween': 'ctyj',
  'cameraeffect': 'jtlj',
  'camerashake': 'jtzd',
  'focusout': 'jsmh',
  'focusparam': 'jsys',
  'curtain': 'fxmb',
  'bgeffect': 'cxtx',
  'effect': 'dctx',
};

const editorFields = <String, (String, List<EditorField>)>{
  'dialogue': (
    '对白',
    [
      EditorField('name', '说话人'),
      EditorField('text', '台词', FieldType.multiline),
    ],
  ),
  'dialog': ('清除对白框', []),
  'background': (
    '背景',
    [
      EditorField('image', '背景（留空清除）', FieldType.background),
      _x,
      _y,
      _xScale,
      _yScale,
      _adapt,
      _fade,
      _block,
    ],
  ),
  'image': (
    '插图 / CG',
    [
      EditorField('image', '插图（留空清除）', FieldType.cg),
      _x,
      _y,
      _xScale,
      _yScale,
      _adapt,
      _fade,
      _block,
    ],
  ),
  'character': (
    '立绘（旧版双人指令）',
    [
      EditorField('name', '左侧 / 中间立绘', FieldType.character),
      EditorField('name2', '右侧立绘（可选）', FieldType.character),
      EditorField('focus', '焦点', FieldType.choice, '0', {
        '0': '全部明亮',
        '1': '左侧 / 中间明亮',
        '2': '右侧明亮',
        '3': '全部变暗',
      }),
      EditorField('fadetime', '淡入淡出（秒）', FieldType.number, '0.15'),
      EditorField('enter', '左侧 / 中间入场方向', FieldType.choice, '', {
        '': '无',
        'left': '从左',
        'right': '从右',
        'up': '从上',
        'down': '从下',
      }),
      EditorField('enter2', '右侧入场方向', FieldType.choice, '', {
        '': '无',
        'left': '从左',
        'right': '从右',
        'up': '从上',
        'down': '从下',
      }),
      EditorField('xpos1', '左侧 / 中间 X', FieldType.number, '0'),
      EditorField('ypos1', '左侧 / 中间 Y', FieldType.number, '0'),
      EditorField('xpos2', '右侧 X', FieldType.number, '0'),
      EditorField('ypos2', '右侧 Y', FieldType.number, '0'),
    ],
  ),
  'charslot': (
    '立绘',
    [
      _slot,
      EditorField('name', '立绘或表情差分', FieldType.character),
      EditorField('focus', '焦点站位', FieldType.choice, '', {
        '': '跟随默认（全部明亮）',
        'all': '全部明亮',
        'l': '左明亮',
        'm': '中明亮',
        'r': '右明亮',
        'l,r': '左右明亮',
        'l,m': '左中明亮',
        'm,r': '中右明亮',
        'none': '全部压暗',
      }),
      EditorField('action', '动作', FieldType.choice, '', {
        '': '无',
        'move': '位移',
        'setpos': '瞬移定位',
        'jump': '跳跃',
        'shake': '震动',
        'shakemove': '震动位移',
        'zoom': '缩放',
      }),
      EditorField('posfrom', '起点坐标 X,Y', FieldType.text),
      EditorField('posto', '终点坐标 X,Y', FieldType.text, '0,0'),
      EditorField('scale', '缩放倍数（仅缩放动作）', FieldType.number),
      EditorField('poszoom', '缩放轴心 X,Y（0–1）', FieldType.text),
      EditorField('duration', '过渡（秒）', FieldType.number, '0'),
      EditorField('isblock', '等待演出完成', FieldType.toggle, 'false'),
      EditorField('power', '动作幅度（跳跃/震动）', FieldType.number),
      EditorField('times', '动作次数（跳跃/震动）', FieldType.number),
      EditorField('afrom', '起始不透明度（0–1，需与目标同填）', FieldType.number),
      EditorField('ato', '目标不透明度（0–1，需与起始同填）', FieldType.number),
      EditorField('bstart', '顶部黑化起点（0–1，-1 关闭）', FieldType.number),
      EditorField('bend', '顶部黑化终点（0–1，>0 生效）', FieldType.number),
    ],
  ),
  'charactercutin': (
    '立绘切入',
    [
      EditorField('widgetid', '窗口 ID', FieldType.text, '1'),
      EditorField('name', '切入立绘（留空关闭窗口）', FieldType.character),
      EditorField(
        'fadestyle',
        '展开样式',
        FieldType.choice,
        'fade',
        _fadeStyleOptions,
      ),
      EditorField('offsetx', '窗口 X 偏移', FieldType.number, '0'),
      EditorField('offsety', '窗口 Y 偏移', FieldType.number, '0'),
      EditorField('width', '窗口宽度', FieldType.number, '200'),
      EditorField('povx', '立绘视口 X（可选）', FieldType.number),
      EditorField('povy', '立绘视口 Y（可选）', FieldType.number),
      EditorField('zoom', '立绘缩放（可选）', FieldType.number),
      EditorField('fadetime', '淡入淡出（秒）', FieldType.number, '0.4'),
      _block,
      EditorField('charoffsetx', '立绘初始 X 偏移（可选）', FieldType.number),
      EditorField('charoffsety', '立绘初始 Y 偏移（可选）', FieldType.number),
    ],
  ),
  'subtitle': (
    '舞台文字',
    [
      EditorField('text', '文字（留空清除）', FieldType.multiline),
      EditorField('x', 'X', FieldType.number, '240'),
      EditorField('y', 'Y', FieldType.number, '300'),
      EditorField('width', '宽度', FieldType.number, '800'),
      EditorField('size', '字号', FieldType.number, '36'),
      EditorField('alignment', '对齐', FieldType.choice, 'center', {
        'left': '左',
        'center': '居中',
        'right': '右',
      }),
    ],
  ),
  'playmusic': (
    '播放 BGM',
    [
      EditorField('key', 'BGM', FieldType.music),
      EditorField('intro', '前奏（可选）', FieldType.music),
      _volume,
      EditorField('crossfade', '交叉淡化（秒）', FieldType.number, '0'),
    ],
  ),
  'stopmusic': ('停止 BGM', [_fade]),
  'musicvolume': ('调整 BGM 音量', [_volume, _fade]),
  'playsound': (
    '播放音效',
    [
      EditorField('key', '音效', FieldType.sound),
      EditorField('channel', '声道（可选）'),
      _volume,
      EditorField('loop', '循环', FieldType.toggle, 'false'),
    ],
  ),
  'stopsound': ('停止音效', [EditorField('channel', '声道（留空停止全部）'), _fade]),
  'soundvolume': ('调整音效音量', [EditorField('channel', '声道'), _volume, _fade]),
  'delay': ('等待', [EditorField('time', '秒', FieldType.number, '1')]),
  'decision': (
    '分支选项',
    [
      EditorField('options', '选项文案（分号分隔）', FieldType.text, '选项一;选项二'),
      EditorField('values', '选项值（分号分隔）', FieldType.text, '1;2'),
    ],
  ),
  'predicate': ('分支条件', [EditorField('references', '匹配选项值（分号分隔，留空=全部汇合）')]),
  'label': ('跳转标签', [EditorField('name', '标签名称')]),
  'warp': ('跳转至标签', [EditorField('name', '目标标签名称')]),
  'blocker': (
    '遮罩',
    [
      EditorField('style', '遮罩样式', FieldType.choice, '', {
        'default': '标准淡入',
        'slider': '水平滑动幕布',
        'verticalslider': '垂直滑动幕布',
      }),
      EditorField('r', '红（0–1）', FieldType.number, '0'),
      EditorField('g', '绿（0–1）', FieldType.number, '0'),
      EditorField('b', '蓝（0–1）', FieldType.number, '0'),
      EditorField('a', '不透明度（0–1）', FieldType.number, '1'),
      _fade,
      _block,
      EditorField('inverse', '滑动反向（仅滑动幕布）', FieldType.toggle),
      EditorField('afrom', '起始不透明度（可选，0–1）', FieldType.number),
    ],
  ),
  'backgroundtween': ('背景运镜', _tweenFields),
  'imagetween': ('插图运镜', _tweenFields),
  'cameraeffect': (
    '镜头滤镜',
    [
      EditorField('effect', '滤镜类型', FieldType.choice, 'Grayscale', {
        'Grayscale': '灰度',
        'Colorinverse': '反色',
      }),
      EditorField('keep', '保持生效', FieldType.toggle, 'true'),
      EditorField('amount', '强度（0–1）', FieldType.number, '1'),
      EditorField('initamount', '起始强度（可选，0–1）', FieldType.number),
      EditorField('fadetime', '淡入淡出（秒）', FieldType.number, '0.4'),
      _block,
    ],
  ),
  'camerashake': (
    '镜头震动',
    [
      EditorField('duration', '时长（秒，<0 为持续震动）', FieldType.number, '0.5'),
      EditorField('xstrength', '水平强度', FieldType.number, '20'),
      EditorField('ystrength', '垂直强度', FieldType.number, '20'),
      EditorField('vibrato', '震动频率', FieldType.number, '30'),
      EditorField('randomness', '随机性', FieldType.number, '90'),
      EditorField('fadeout', '逐渐衰减', FieldType.toggle, 'true'),
      EditorField('stop', '停止持续震动', FieldType.toggle, 'false'),
      _block,
    ],
  ),
  'focusout': (
    '景深模糊',
    [
      EditorField('type', '目标图层', FieldType.choice, 'bg', {
        'bg': '背景',
        'char': '立绘',
        'cg': '插图 / CG',
        'lbg': '大背景',
        'cgitem': 'CG 道具',
      }),
      EditorField('to', '目标模糊度（0–1）', FieldType.number, '0.8'),
      EditorField('from', '起始模糊度（可选，0–1）', FieldType.number),
      EditorField('duration', '过渡（秒）', FieldType.number, '0.5'),
      _block,
      EditorField('id', 'CG 道具 ID（仅 CG 道具）'),
    ],
  ),
  'focusparam': (
    '景深样式',
    [
      EditorField('blur', '启用高斯模糊', FieldType.toggle, 'true'),
      EditorField('effect', '失焦附加滤镜', FieldType.choice, 'None', {
        'None': '无',
        'Grayscale': '灰度',
        'Colorinverse': '反色',
      }),
    ],
  ),
  'curtain': (
    '方向幕布',
    [
      EditorField('direction', '方向（留空清除全部）', FieldType.choice, '0', {
        '': '清除全部',
        '0': '从上（0）',
        '1': '右上斜向（1）',
        '2': '从右（2）',
        '3': '右下斜向（3）',
        '4': '从下（4）',
        '5': '左下斜向（5）',
        '6': '从左（6）',
        '7': '左上斜向（7）',
      }),
      EditorField('fillfrom', '起始占比（0–1）', FieldType.number, '0'),
      EditorField('fillto', '目标占比（0–1）', FieldType.number, '0.15'),
      EditorField('a', '不透明度（0–1）', FieldType.number, '1'),
      EditorField('afrom', '起始不透明度（可选，0–1）', FieldType.number),
      EditorField('grad', '边缘渐变', FieldType.toggle, 'false'),
      EditorField('fadetime', '过渡（秒）', FieldType.number, '0.4'),
      EditorField('delay', '延迟（秒）', FieldType.number, '0'),
      _block,
    ],
  ),
  'bgeffect': ('持续特效', _fx),
  'effect': ('单次特效', _fx),
};

/// 剧本台与台本导出的单条对白/舞台文字行。
class ScriptRowRef {
  const ScriptRowRef({
    required this.sceneIndex,
    required this.beatIndex,
    required this.commandIndex,
    required this.sceneTitle,
    required this.beatTitle,
    required this.command,
  });

  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final String sceneTitle;
  final String beatTitle;
  final EditCommand command;

  String get speaker =>
      command.tag == 'dialogue' ? command.value('name') : '[舞台文字]';
  String get text => command.value('text');
  bool get isDialogue => command.tag == 'dialogue';
}

/// 剧本台展示条目类型（含可编辑文字行与只读分支/结构提示行）。
enum ScriptTableEntryKind {
  dialogue,
  subtitle,
  decision,
  predicate,
  label,
  beatBreak,
}

/// 剧本台表格单条展示项：保留可编辑行引用，并纳入只读结构提示行。
class ScriptTableEntry {
  const ScriptTableEntry({
    required this.kind,
    required this.sceneIndex,
    required this.beatIndex,
    required this.commandIndex,
    required this.sceneTitle,
    required this.beatTitle,
    this.command,
    this.row,
    this.summary = '',
  });

  final ScriptTableEntryKind kind;
  final int sceneIndex;
  final int beatIndex;
  final int commandIndex;
  final String sceneTitle;
  final String beatTitle;
  final EditCommand? command;
  final ScriptRowRef? row;
  final String summary;

  bool get isEditable => row != null;
  bool get isStructure => row == null;
  bool get isBeatBreak => kind == ScriptTableEntryKind.beatBreak;
}

String _formatDecisionSummary(EditCommand command) {
  final raw = command.value('options');
  if (raw.trim().isEmpty) return '分支选项（空）';
  final labels = [
    for (final item in raw.split(';'))
      item.replaceFirst(RegExp(r'^&'), '').trim(),
  ].where((s) => s.isNotEmpty).toList();
  return labels.isEmpty ? '分支选项（空）' : '分支选项：${labels.join(' / ')}';
}

String _formatPredicateSummary(
  EditCommand command, {
  Map<String, String> latestDecisionOptions = const {},
}) {
  final raw = command.value('references').trim();
  if (raw.isEmpty) return '分支汇合';
  final refs = [
    for (final item in raw.split(';'))
      if (item.trim().isNotEmpty) item.trim(),
  ];
  if (refs.isEmpty) return '分支汇合';
  final parts = [
    for (final ref in refs)
      latestDecisionOptions[ref]?.isNotEmpty == true
          ? '$ref（${latestDecisionOptions[ref]}）'
          : ref,
  ];
  return '分支条件：选项 ${parts.join('、')}';
}

Map<String, String> _decisionOptionLabels(EditCommand command) {
  final opts = command.value('options').split(';');
  final vals = command.value('values').split(';');
  final map = <String, String>{};
  for (var i = 0; i < opts.length && i < vals.length; i++) {
    final v = vals[i].trim();
    final label = opts[i].replaceFirst(RegExp(r'^&'), '').trim();
    if (v.isNotEmpty && label.isNotEmpty) {
      map[v] = label;
    }
  }
  return map;
}

/// 收集剧本台表格条目（可编辑对白/文字 + 只读分支/标签/分镜切换提示行）。
///
/// 保持 [collectScriptRows] 原有语义不变，供导出与脚本行筛选继续复用。
List<ScriptTableEntry> collectScriptTableEntries(
  EditorProject project, {
  int? sceneIndex,
}) {
  final entries = <ScriptTableEntry>[];
  for (final (s, scene) in project.scenes.indexed) {
    if (sceneIndex != null && s != sceneIndex) continue;
    var latestOptions = const <String, String>{};
    for (final (b, beat) in scene.beats.indexed) {
      final beatEntries = <ScriptTableEntry>[];
      for (final (c, command) in beat.commands.indexed) {
        switch (command.tag) {
          case 'dialogue' || 'subtitle':
            final row = ScriptRowRef(
              sceneIndex: s,
              beatIndex: b,
              commandIndex: c,
              sceneTitle: scene.title,
              beatTitle: beat.title,
              command: command,
            );
            beatEntries.add(
              ScriptTableEntry(
                kind: command.tag == 'dialogue'
                    ? ScriptTableEntryKind.dialogue
                    : ScriptTableEntryKind.subtitle,
                sceneIndex: s,
                beatIndex: b,
                commandIndex: c,
                sceneTitle: scene.title,
                beatTitle: beat.title,
                command: command,
                row: row,
              ),
            );
          case 'decision':
            latestOptions = _decisionOptionLabels(command);
            beatEntries.add(
              ScriptTableEntry(
                kind: ScriptTableEntryKind.decision,
                sceneIndex: s,
                beatIndex: b,
                commandIndex: c,
                sceneTitle: scene.title,
                beatTitle: beat.title,
                command: command,
                summary: _formatDecisionSummary(command),
              ),
            );
          case 'predicate':
            final rawRefs = command.value('references').trim();
            beatEntries.add(
              ScriptTableEntry(
                kind: ScriptTableEntryKind.predicate,
                sceneIndex: s,
                beatIndex: b,
                commandIndex: c,
                sceneTitle: scene.title,
                beatTitle: beat.title,
                command: command,
                summary: _formatPredicateSummary(
                  command,
                  latestDecisionOptions: latestOptions,
                ),
              ),
            );
            if (rawRefs.isEmpty) {
              latestOptions = const {};
            }
          case 'label':
            final name = command.value('name').trim();
            beatEntries.add(
              ScriptTableEntry(
                kind: ScriptTableEntryKind.label,
                sceneIndex: s,
                beatIndex: b,
                commandIndex: c,
                sceneTitle: scene.title,
                beatTitle: beat.title,
                command: command,
                summary: '跳转标签：${name.isEmpty ? '（未命名）' : name}',
              ),
            );
        }
      }
      if (beatEntries.isEmpty) continue;
      entries.add(
        ScriptTableEntry(
          kind: ScriptTableEntryKind.beatBreak,
          sceneIndex: s,
          beatIndex: b,
          commandIndex: -1,
          sceneTitle: scene.title,
          beatTitle: beat.title,
          summary: '${scene.title} / ${beat.title}',
        ),
      );
      entries.addAll(beatEntries);
    }
  }
  return entries;
}

/// 剧本台查找替换作用域。
enum ScriptReplaceScope { project, currentScene }

/// 剧本台查找替换目标字段。
enum ScriptReplaceField { all, text, speaker }

/// 剧本台单处查找命中。
class ScriptReplaceMatch {
  const ScriptReplaceMatch({
    required this.row,
    required this.inSpeaker,
    required this.start,
    required this.end,
    required this.original,
  });

  final ScriptRowRef row;
  final bool inSpeaker;
  final int start;
  final int end;
  final String original;

  String get rowKey => '${row.sceneIndex}:${row.beatIndex}:${row.commandIndex}';
  String get key => '$rowKey:${inSpeaker ? "s" : "t"}:$start';
}

/// 查找剧本台内所有非重叠匹配项。
List<ScriptReplaceMatch> findScriptMatches(
  EditorProject project,
  String query, {
  required ScriptReplaceScope scope,
  required ScriptReplaceField field,
  int? sceneIndex,
  bool caseSensitive = false,
}) {
  if (query.isEmpty) return const [];
  final needle = caseSensitive ? query : query.toLowerCase();
  final rows = collectScriptRows(
    project,
    sceneIndex: scope == ScriptReplaceScope.currentScene ? sceneIndex : null,
  );
  final matches = <ScriptReplaceMatch>[];

  void scanField(ScriptRowRef row, String source, {required bool inSpeaker}) {
    final haystack = caseSensitive ? source : source.toLowerCase();
    var offset = 0;
    while (offset <= haystack.length - needle.length) {
      final hit = haystack.indexOf(needle, offset);
      if (hit < 0) break;
      final end = hit + needle.length;
      matches.add(
        ScriptReplaceMatch(
          row: row,
          inSpeaker: inSpeaker,
          start: hit,
          end: end,
          original: source.substring(hit, end),
        ),
      );
      offset = end;
    }
  }

  for (final row in rows) {
    if (row.isDialogue &&
        (field == ScriptReplaceField.all ||
            field == ScriptReplaceField.speaker)) {
      scanField(row, row.speaker, inSpeaker: true);
    }
    if (field == ScriptReplaceField.all || field == ScriptReplaceField.text) {
      scanField(row, row.text, inSpeaker: false);
    }
  }
  return matches;
}

String _replaceAllWithCount(
  String source,
  String query,
  String replacement, {
  required bool caseSensitive,
  required void Function() onHit,
}) {
  if (query.isEmpty) return source;
  final needle = caseSensitive ? query : query.toLowerCase();
  final haystack = caseSensitive ? source : source.toLowerCase();
  final buf = StringBuffer();
  var offset = 0;
  var changed = false;
  while (offset <= haystack.length - needle.length) {
    final hit = haystack.indexOf(needle, offset);
    if (hit < 0) break;
    buf
      ..write(source.substring(offset, hit))
      ..write(replacement);
    onHit();
    changed = true;
    offset = hit + needle.length;
  }
  if (!changed) return source;
  buf.write(source.substring(offset));
  return buf.toString();
}

/// 替换单处命中，返回更新后的作品副本。
EditorProject applyScriptReplaceMatch(
  EditorProject project,
  ScriptReplaceMatch match,
  String replacement,
) {
  final row = match.row;
  if (row.sceneIndex < 0 || row.sceneIndex >= project.scenes.length) {
    return project;
  }
  final targetScene = project.scenes[row.sceneIndex];
  if (row.beatIndex < 0 || row.beatIndex >= targetScene.beats.length) {
    return project;
  }
  final targetBeat = targetScene.beats[row.beatIndex];
  if (row.commandIndex < 0 || row.commandIndex >= targetBeat.commands.length) {
    return project;
  }
  final cmd = targetBeat.commands[row.commandIndex];
  final key = match.inSpeaker ? 'name' : 'text';
  if (match.inSpeaker && cmd.tag != 'dialogue') return project;
  final current = cmd.value(key);
  if (match.start < 0 || match.end > current.length || match.start > match.end) {
    return project;
  }
  final updated = current.replaceRange(match.start, match.end, replacement);
  if (updated == current) return project;
  final nextCommands = [...targetBeat.commands]
    ..[row.commandIndex] = cmd.withArgs({key: updated});
  final nextBeats = [...targetScene.beats]
    ..[row.beatIndex] = targetBeat.copyWith(commands: nextCommands);
  final nextScenes = [...project.scenes]
    ..[row.sceneIndex] = targetScene.copyWith(beats: nextBeats);
  return project.copyWith(scenes: nextScenes);
}

/// 预览或执行批量替换（纯函数，不修改原对象）。
({
  EditorProject project,
  int replacedCount,
  int affectedRows,
  List<String> previewSamples,
})
applyScriptReplaceAll(
  EditorProject project,
  String query,
  String replacement, {
  required ScriptReplaceScope scope,
  required ScriptReplaceField field,
  int? sceneIndex,
  bool caseSensitive = false,
  int maxSamples = 5,
}) {
  if (query.isEmpty) {
    return (
      project: project,
      replacedCount: 0,
      affectedRows: 0,
      previewSamples: const [],
    );
  }
  var totalReplaced = 0;
  var affectedRows = 0;
  final samples = <String>[];
  final scenes = <EditorScene>[];
  var projectChanged = false;

  for (final (s, scene) in project.scenes.indexed) {
    if (scope == ScriptReplaceScope.currentScene && s != sceneIndex) {
      scenes.add(scene);
      continue;
    }
    var sceneChanged = false;
    final beats = <StoryBeat>[];
    for (final beat in scene.beats) {
      var beatChanged = false;
      final commands = <EditCommand>[];
      for (final cmd in beat.commands) {
        if (cmd.tag != 'dialogue' && cmd.tag != 'subtitle') {
          commands.add(cmd);
          continue;
        }
        var rowHits = 0;
        var nextName = cmd.tag == 'dialogue' ? cmd.value('name') : '';
        var nextText = cmd.value('text');
        final oldName = nextName;
        final oldText = nextText;
        if (cmd.tag == 'dialogue' &&
            (field == ScriptReplaceField.all ||
                field == ScriptReplaceField.speaker)) {
          nextName = _replaceAllWithCount(
            oldName,
            query,
            replacement,
            caseSensitive: caseSensitive,
            onHit: () => rowHits++,
          );
        }
        if (field == ScriptReplaceField.all ||
            field == ScriptReplaceField.text) {
          nextText = _replaceAllWithCount(
            oldText,
            query,
            replacement,
            caseSensitive: caseSensitive,
            onHit: () => rowHits++,
          );
        }
        if (rowHits > 0) {
          totalReplaced += rowHits;
          final changedArgs = <String, String>{};
          if (nextName != oldName) changedArgs['name'] = nextName;
          if (nextText != oldText) changedArgs['text'] = nextText;
          if (changedArgs.isNotEmpty) {
            affectedRows++;
            beatChanged = true;
            sceneChanged = true;
            projectChanged = true;
            commands.add(cmd.withArgs(changedArgs));
            if (samples.length < maxSamples) {
              final beforeLabel = cmd.tag == 'dialogue'
                  ? '${oldName.isEmpty ? '旁白' : oldName}：$oldText'
                  : oldText;
              final afterLabel = cmd.tag == 'dialogue'
                  ? '${nextName.isEmpty ? '旁白' : nextName}：$nextText'
                  : nextText;
              samples.add('$beforeLabel → $afterLabel');
            }
            continue;
          }
        }
        commands.add(cmd);
      }
      beats.add(beatChanged ? beat.copyWith(commands: commands) : beat);
    }
    scenes.add(sceneChanged ? scene.copyWith(beats: beats) : scene);
  }

  return (
    project: projectChanged ? project.copyWith(scenes: scenes) : project,
    replacedCount: totalReplaced,
    affectedRows: affectedRows,
    previewSamples: samples,
  );
}

/// 剧本台多行粘贴自动成镜策略。
enum ScriptPasteSplitMode {
  currentBeat,
  blankLine,
  everyNLines,
  marker,
}

/// 多行粘贴解析后的单行记录（含说话人继承与异常提示）。
class ScriptPasteLine {
  const ScriptPasteLine({
    required this.lineNumber,
    required this.rawLine,
    required this.rawSpeaker,
    required this.resolvedSpeaker,
    required this.text,
    this.inheritedSpeaker = false,
    this.isWarning = false,
    this.warningMessage,
  });

  final int lineNumber;
  final String rawLine;
  final String rawSpeaker;
  final String resolvedSpeaker;
  final String text;
  final bool inheritedSpeaker;
  final bool isWarning;
  final String? warningMessage;
}

/// 多行粘贴按策略分组后的分镜草稿。
class ScriptPasteBeatGroup {
  const ScriptPasteBeatGroup({this.title, required this.lines});

  final String? title;
  final List<ScriptPasteLine> lines;
}

final _pasteMarkerPattern = RegExp(r'^【([^】]+)】\s*$');

/// 解析粘贴的多行对白文本，按成镜策略分组并标注继承与异常行。
List<ScriptPasteBeatGroup> parseScriptPaste(
  String source, {
  required ScriptPasteSplitMode mode,
  int linesPerBeat = 4,
  String initialSpeaker = '',
}) {
  final rawLines = source.split(RegExp(r'\r?\n'));
  var lastSpeaker = initialSpeaker.trim();
  final groups = <ScriptPasteBeatGroup>[];
  var currentLines = <ScriptPasteLine>[];
  String? currentTitle;

  void flushGroup() {
    if (currentLines.isEmpty) return;
    groups.add(
      ScriptPasteBeatGroup(
        title: currentTitle,
        lines: List.unmodifiable(currentLines),
      ),
    );
    currentLines = [];
    currentTitle = null;
  }

  final chunkSize = linesPerBeat.clamp(1, 50);

  for (var i = 0; i < rawLines.length; i++) {
    final raw = rawLines[i];
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (mode == ScriptPasteSplitMode.blankLine) {
        flushGroup();
      }
      continue;
    }

    if (mode == ScriptPasteSplitMode.marker) {
      final marker = _pasteMarkerPattern.firstMatch(trimmed);
      if (marker != null) {
        flushGroup();
        currentTitle = marker.group(1)!.trim();
        continue;
      }
      if (trimmed.startsWith('【') && !trimmed.contains('】')) {
        currentLines.add(
          ScriptPasteLine(
            lineNumber: i + 1,
            rawLine: raw,
            rawSpeaker: '',
            resolvedSpeaker: lastSpeaker,
            text: trimmed,
            inheritedSpeaker: lastSpeaker.isNotEmpty,
            isWarning: true,
            warningMessage: '分镜标记缺少右括号 】',
          ),
        );
        continue;
      }
    }

    final fullColon = trimmed.indexOf('：');
    final halfColon = trimmed.indexOf(':');
    int colonIndex;
    if (fullColon >= 0 && halfColon >= 0) {
      colonIndex = fullColon < halfColon ? fullColon : halfColon;
    } else {
      colonIndex = fullColon >= 0 ? fullColon : halfColon;
    }

    final rawSpeaker = colonIndex >= 0
        ? trimmed.substring(0, colonIndex).trim()
        : '';
    final text = colonIndex >= 0
        ? trimmed.substring(colonIndex + 1).trim()
        : trimmed;

    final inherited = rawSpeaker.isEmpty && lastSpeaker.isNotEmpty;
    final resolvedSpeaker = rawSpeaker.isNotEmpty ? rawSpeaker : lastSpeaker;
    if (rawSpeaker.isNotEmpty) {
      lastSpeaker = rawSpeaker;
    }

    String? warning;
    if (colonIndex >= 0 && text.isEmpty) {
      warning = '台词内容为空';
    } else if (rawSpeaker.length > 24) {
      warning = '说话人过长，请检查冒号位置';
    }

    currentLines.add(
      ScriptPasteLine(
        lineNumber: i + 1,
        rawLine: raw,
        rawSpeaker: rawSpeaker,
        resolvedSpeaker: resolvedSpeaker,
        text: text,
        inheritedSpeaker: inherited,
        isWarning: warning != null,
        warningMessage: warning,
      ),
    );

    if (mode == ScriptPasteSplitMode.everyNLines &&
        currentLines.length >= chunkSize) {
      flushGroup();
    }
  }
  flushGroup();
  return groups;
}

/// 展平粘贴分组中的所有对白行。
List<ScriptPasteLine> flattenPasteLines(List<ScriptPasteBeatGroup> groups) => [
  for (final group in groups)
    for (final line in group.lines) line,
];

/// 按出现频次降序提取作品中最常用的说话人名称（用于检查器快捷芯片）。
List<String> collectFrequentSpeakers(EditorProject project, {int limit = 6}) {
  if (limit <= 0) return const [];
  final counts = <String, int>{};
  for (final scene in project.scenes) {
    for (final beat in scene.beats) {
      for (final command in beat.commands) {
        if (command.tag != 'dialogue') continue;
        final name = command.value('name').trim();
        if (name.isEmpty) continue;
        counts.update(name, (n) => n + 1, ifAbsent: () => 1);
      }
    }
  }
  final entries = counts.entries.toList()
    ..sort((a, b) {
      final byCount = b.value.compareTo(a.value);
      return byCount != 0 ? byCount : a.key.compareTo(b.key);
    });
  return [for (final entry in entries.take(limit)) entry.key];
}

/// 收集作品中所有对白与舞台文字行（可按幕过滤）。
List<ScriptRowRef> collectScriptRows(EditorProject project, {int? sceneIndex}) {
  final rows = <ScriptRowRef>[];
  for (final (s, scene) in project.scenes.indexed) {
    if (sceneIndex != null && s != sceneIndex) continue;
    for (final (b, beat) in scene.beats.indexed) {
      for (final (c, command) in beat.commands.indexed) {
        if (command.tag == 'dialogue' || command.tag == 'subtitle') {
          rows.add(
            ScriptRowRef(
              sceneIndex: s,
              beatIndex: b,
              commandIndex: c,
              sceneTitle: scene.title,
              beatTitle: beat.title,
              command: command,
            ),
          );
        }
      }
    }
  }
  return rows;
}

/// 导出可读纯文本台本（TXT）。
String exportScriptTxt(EditorProject project, {int? sceneIndex}) {
  final buf = StringBuffer()..writeln(project.title);
  var lastScene = -1;
  var lastBeat = -1;
  for (final row in collectScriptRows(project, sceneIndex: sceneIndex)) {
    if (row.sceneIndex != lastScene) {
      buf
        ..writeln()
        ..writeln('=== ${row.sceneTitle} ===');
      lastScene = row.sceneIndex;
      lastBeat = -1;
    }
    if (row.beatIndex != lastBeat) {
      buf.writeln('--- ${row.beatTitle} ---');
      lastBeat = row.beatIndex;
    }
    final text = row.text.trim();
    if (text.isEmpty) continue;
    if (row.isDialogue) {
      final speaker = row.speaker.trim();
      buf.writeln(speaker.isEmpty ? text : '$speaker：$text');
    } else {
      buf.writeln('[文字] $text');
    }
  }
  return buf.toString();
}

/// 导出 UTF-8 CSV 表格台本（含 BOM 便于 Excel 直接打开）。
String _csvCell(String value) {
  final needsQuote =
      value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r');
  if (!needsQuote) return value;
  return '"${value.replaceAll('"', '""')}"';
}

/// 导出 UTF-8 CSV 表格台本（含 BOM 便于 Excel 直接打开）。
String exportScriptCsv(EditorProject project, {int? sceneIndex}) {
  final buf = StringBuffer(
    '${String.fromCharCode(0xFEFF)}幕,分镜,序号,类型,说话人,台词\r\n',
  );
  for (final row in collectScriptRows(project, sceneIndex: sceneIndex)) {
    final fields = [
      row.sceneTitle,
      row.beatTitle,
      '${row.commandIndex + 1}',
      row.isDialogue ? '对白' : '舞台文字',
      row.isDialogue ? row.speaker : '',
      row.text,
    ];
    buf.writeln(fields.map(_csvCell).join(','));
  }
  return buf.toString();
}

String _srtTimestamp(double seconds) {
  final totalMs = (seconds * 1000).round().clamp(0, 359999999);
  final h = totalMs ~/ 3600000;
  final m = (totalMs % 3600000) ~/ 60000;
  final s = (totalMs % 60000) ~/ 1000;
  final ms = totalMs % 1000;
  return '${h.toString().padLeft(2, '0')}:'
      '${m.toString().padLeft(2, '0')}:'
      '${s.toString().padLeft(2, '0')},'
      '${ms.toString().padLeft(3, '0')}';
}

/// 导出按估算时长顺序排列的 SRT 字幕文件。
String exportScriptSrt(EditorProject project, {int? sceneIndex}) {
  final buf = StringBuffer();
  var cursor = 0.0;
  var index = 1;
  for (final (s, scene) in project.scenes.indexed) {
    if (sceneIndex != null && s != sceneIndex) continue;
    for (final beat in scene.beats) {
      for (final command in beat.commands) {
        final dur = estimateCommandSeconds(command);
        if (command.tag == 'dialogue' || command.tag == 'subtitle') {
          final text = command.value('text').trim();
          if (text.isNotEmpty) {
            final start = cursor;
            final end = cursor + (dur > 0 ? dur : 2.0);
            final speaker = command.tag == 'dialogue'
                ? command.value('name').trim()
                : '';
            final line = speaker.isEmpty ? text : '$speaker：$text';
            buf
              ..writeln(index)
              ..writeln('${_srtTimestamp(start)} --> ${_srtTimestamp(end)}')
              ..writeln(line)
              ..writeln();
            index++;
          }
        }
        cursor += dur;
      }
    }
  }
  return buf.toString();
}

/// 作品草稿的轻量原始表示：不加载素材字节，便于备份扫描与增量传输。
class EditorRawDraft {
  const EditorRawDraft({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.metadataBytes,
    this.positionBytes,
    this.assetDigests = const {},
    this.inlineBlobs = const {},
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final Uint8List metadataBytes;
  final Uint8List? positionBytes;

  /// 本地素材存储键（`local_<sha256>` 或 `prts_<hash>`）到内容 SHA-256 的映射。
  final Map<String, String> assetDigests;

  /// 兼容旧版内嵌素材草稿时提取出的素材字节；标准草稿为空。
  final Map<String, Uint8List> inlineBlobs;
}

final _rawDraftIdPattern = RegExp(r'^[a-f0-9]{32}$');
final _rawLocalAssetKeyPattern = RegExp(r'^local_([a-f0-9]{64})$');
final _rawSha256Pattern = RegExp(r'^[a-f0-9]{64}$');

/// 解析草稿 JSON 的元数据与素材摘要；若为旧版内嵌草稿则转换为标准结构。
EditorRawDraft parseEditorRawDraft(
  Uint8List bytes, {
  Uint8List? positionBytes,
}) {
  if (bytes.length > maxDraftMetadataBytes) {
    throw const FormatException('草稿结构超过 96 MiB');
  }
  final decoded = jsonDecode(utf8.decode(bytes));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('作品文件结构无效');
  }
  if (decoded['draftAssets'] != 1) {
    final project = EditorProject.decode(bytes);
    final metadataBytes = project.encodeDraft();
    final digests = <String, String>{};
    final inlineBlobs = <String, Uint8List>{};
    for (final asset in project.assets.values) {
      final hash = asset.key.substring('local_'.length);
      digests[asset.key] = hash;
      inlineBlobs[asset.key] = asset.bytes;
    }
    for (final asset in project.prtsAssets.values) {
      final data = asset.bytes;
      final digest = asset.sha256;
      if (data == null || digest == null) continue;
      digests[asset.storageKey] = digest;
      inlineBlobs[asset.storageKey] = data;
    }
    return EditorRawDraft(
      id: project.id,
      title: project.title,
      updatedAt: project.updatedAt.toUtc(),
      metadataBytes: metadataBytes,
      positionBytes: positionBytes,
      assetDigests: Map.unmodifiable(digests),
      inlineBlobs: Map.unmodifiable(inlineBlobs),
    );
  }
  final id = decoded['id'];
  final title = decoded['title'];
  final rawUpdatedAt = decoded['updatedAt'];
  if (id is! String ||
      !_rawDraftIdPattern.hasMatch(id) ||
      title is! String ||
      rawUpdatedAt is! String) {
    throw const FormatException('草稿元数据无效');
  }
  final updatedAt = DateTime.tryParse(rawUpdatedAt)?.toUtc();
  if (updatedAt == null) throw const FormatException('草稿更新时间无效');
  final digests = <String, String>{};
  final assets = decoded['assets'];
  if (assets is! List) throw const FormatException('草稿素材列表无效');
  for (final item in assets) {
    if (item is! Map<String, dynamic>) {
      throw const FormatException('草稿素材结构无效');
    }
    final key = item['key'];
    final match = key is String
        ? _rawLocalAssetKeyPattern.firstMatch(key)
        : null;
    if (match == null) throw const FormatException('草稿素材标识无效');
    digests[key as String] = match.group(1)!;
  }
  final prtsAssets = decoded['prtsAssets'];
  if (prtsAssets is List) {
    for (final item in prtsAssets) {
      if (item is! Map<String, dynamic>) {
        throw const FormatException('草稿 PRTS 素材结构无效');
      }
      final uri = PrtsAsset.parseUri(item['uri']);
      final digest = item['sha256'];
      if (digest is! String || !_rawSha256Pattern.hasMatch(digest)) {
        throw const FormatException('草稿 PRTS 素材校验值无效');
      }
      digests[PrtsAsset.keyFor(uri)] = digest;
    }
  }
  return EditorRawDraft(
    id: id,
    title: title,
    updatedAt: updatedAt,
    metadataBytes: bytes,
    positionBytes: positionBytes,
    assetDigests: Map.unmodifiable(digests),
  );
}

/// 将草稿 JSON 克隆为新的副本 ID 与标题（用于冲突保留旧版）。
Uint8List rewriteRawDraftAsCopy(
  Uint8List metadataBytes, {
  required String newId,
  required String newTitle,
  required DateTime updatedAt,
}) {
  if (!_rawDraftIdPattern.hasMatch(newId)) {
    throw const FormatException('作品标识无效');
  }
  final decoded = jsonDecode(utf8.decode(metadataBytes));
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('作品文件结构无效');
  }
  final copy = Map<String, dynamic>.of(decoded)
    ..['id'] = newId
    ..['title'] = newTitle
    ..['updatedAt'] = updatedAt.toUtc().toIso8601String();
  return Uint8List.fromList(utf8.encode(jsonEncode(copy)));
}

/// 扫描本地创作草稿的结果（同时记录因损坏被跳过的草稿数量）。
class EditorDraftScanResult {
  const EditorDraftScanResult({
    required this.drafts,
    this.skippedCorruptedCount = 0,
  });

  final List<EditorRawDraft> drafts;
  final int skippedCorruptedCount;
}

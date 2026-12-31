import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';

/// 工作副本内的稳定对象引用表。
///
/// 作品的公开 JSON 没有场景/分镜/指令 ID（见 `docs/story-editor-agent.md`
/// 「`story_patch` 操作集与稳定引用」），因此引用只在会话侧维护并随工作副本版本序列化。引用一旦分配就不再
/// 复用：移动沿用原引用、复制分配新引用、删除进入失效集合，重新导入无法对齐时整表
/// 重置并让旧引用全部失效。这样任何跨版本的数组下标写入都能被识别为过期引用。
class EditorRefTable {
  EditorRefTable._({
    required this.projectId,
    required List<String> sceneList,
    required List<List<String>> beatList,
    required List<List<List<String>>> commandList,
    required Set<String> invalidatedRefs,
    required int nextSceneCount,
    required int nextBeatCount,
    required int nextCommandCount,
  }) : _sceneRefs = sceneList,
       _beatRefs = beatList,
       _commandRefs = commandList,
       _invalidated = invalidatedRefs,
       _nextScene = nextSceneCount,
       _nextBeat = nextBeatCount,
       _nextCommand = nextCommandCount {
    _assertAligned();
  }

  /// 为新工作副本分配 `s1`、`b1`、`c1` 起始的一整套引用。
  factory EditorRefTable.fromProject(EditorProject project) {
    var nextScene = 0, nextBeat = 0, nextCommand = 0;
    final beatRefs = <List<String>>[];
    final commandRefs = <List<List<String>>>[];
    for (final scene in project.scenes) {
      beatRefs.add([for (final _ in scene.beats) 'b${++nextBeat}']);
      commandRefs.add([
        for (final beat in scene.beats)
          [for (final _ in beat.commands) 'c${++nextCommand}'],
      ]);
    }
    return EditorRefTable._(
      projectId: project.id,
      sceneList: [for (final _ in project.scenes) 's${++nextScene}'],
      beatList: beatRefs,
      commandList: commandRefs,
      invalidatedRefs: <String>{},
      nextSceneCount: nextScene,
      nextBeatCount: nextBeat,
      nextCommandCount: nextCommand,
    );
  }

  /// 反序列化引用表。[project] 非空时校验形状与作品一致。
  factory EditorRefTable.fromJson(
    Map<String, dynamic> json, {
    EditorProject? project,
  }) {
    if (json['version'] != 1) throw const FormatException('引用表版本不支持');
    final projectId = json['projectId'];
    final next = json['next'];
    if (projectId is! String || next is! Map) {
      throw const FormatException('引用表结构无效');
    }
    final nextScene = next['scene'], nextBeat = next['beat'];
    final nextCommand = next['command'];
    if (nextScene is! int || nextBeat is! int || nextCommand is! int) {
      throw const FormatException('引用表计数器无效');
    }
    final sceneRefs = <String>[];
    final beatRefs = <List<String>>[];
    final commandRefs = <List<List<String>>>[];
    for (final scene in json['scenes'] as List? ?? const []) {
      if (scene is! Map) throw const FormatException('引用表场景结构无效');
      final ref = scene['ref'];
      if (ref is! String || !_sceneRef.hasMatch(ref)) {
        throw const FormatException('引用表场景引用无效');
      }
      sceneRefs.add(ref);
      final beats = <String>[];
      final commands = <List<String>>[];
      for (final beat in scene['beats'] as List? ?? const []) {
        if (beat is! Map) throw const FormatException('引用表分镜结构无效');
        final beatRef = beat['ref'];
        if (beatRef is! String || !_beatRef.hasMatch(beatRef)) {
          throw const FormatException('引用表分镜引用无效');
        }
        beats.add(beatRef);
        final refs = <String>[];
        for (final command in beat['commands'] as List? ?? const []) {
          if (command is! String || !_commandRef.hasMatch(command)) {
            throw const FormatException('引用表指令引用无效');
          }
          refs.add(command);
        }
        commands.add(refs);
      }
      beatRefs.add(beats);
      commandRefs.add(commands);
    }
    final invalidated = <String>{
      for (final ref in json['invalidated'] as List? ?? const [])
        if (ref is String) ref,
    };
    final table = EditorRefTable._(
      projectId: projectId,
      sceneList: sceneRefs,
      beatList: beatRefs,
      commandList: commandRefs,
      invalidatedRefs: invalidated,
      nextSceneCount: nextScene,
      nextBeatCount: nextBeat,
      nextCommandCount: nextCommand,
    );
    if (project != null && !table.matches(project)) {
      throw const FormatException('引用表与作品结构不一致');
    }
    return table;
  }

  static final _sceneRef = RegExp(r'^s[1-9][0-9]*$');
  static final _beatRef = RegExp(r'^b[1-9][0-9]*$');
  static final _commandRef = RegExp(r'^c[1-9][0-9]*$');

  final String projectId;
  final List<String> _sceneRefs;
  final List<List<String>> _beatRefs;
  final List<List<List<String>>> _commandRefs;
  final Set<String> _invalidated;
  int _nextScene, _nextBeat, _nextCommand;

  List<String> get sceneRefs => List.unmodifiable(_sceneRefs);

  /// 已失效引用（删除、重置后不可再写入）。数量上限避免引用表无限增长。
  Set<String> get invalidated => Set.unmodifiable(_invalidated);

  static const _invalidatedLimit = 2000;

  List<String> beatRefsOf(String sceneRef) =>
      List.unmodifiable(_beatRefs[_sceneRefs.indexOf(sceneRef)]);

  List<String> commandRefsOf(String beatRef) {
    final location = beatLocation(beatRef);
    if (location == null) return const [];
    return List.unmodifiable(
      _commandRefs[location.scene][location.beat],
    );
  }

  String? sceneRefAt(int sceneIndex) => _sceneRefs.elementAtOrNull(sceneIndex);

  String? beatRefAt(int sceneIndex, int beatIndex) =>
      _beatRefs.elementAtOrNull(sceneIndex)?.elementAtOrNull(beatIndex);

  String? commandRefAt(int sceneIndex, int beatIndex, int commandIndex) =>
      _commandRefs
          .elementAtOrNull(sceneIndex)
          ?.elementAtOrNull(beatIndex)
          ?.elementAtOrNull(commandIndex);

  int? sceneIndex(String sceneRef) {
    final index = _sceneRefs.indexOf(sceneRef);
    return index < 0 ? null : index;
  }

  ({int scene, int beat})? beatLocation(String beatRef) {
    for (final (s, beats) in _beatRefs.indexed) {
      final b = beats.indexOf(beatRef);
      if (b >= 0) return (scene: s, beat: b);
    }
    return null;
  }

  ({int scene, int beat, int command})? commandLocation(String commandRef) {
    for (final (s, commands) in _commandRefs.indexed) {
      for (final (b, refs) in commands.indexed) {
        final c = refs.indexOf(commandRef);
        if (c >= 0) return (scene: s, beat: b, command: c);
      }
    }
    return null;
  }

  /// 引用当前是否可用：既存在于结构中，也未进入失效集合。
  bool isValid(String ref) =>
      !_invalidated.contains(ref) &&
      (sceneIndex(ref) != null ||
          beatLocation(ref) != null ||
          commandLocation(ref) != null);

  /// 任意层级引用所属的幕引用。
  String? sceneRefOf(String ref) {
    if (_sceneRef.hasMatch(ref)) {
      return sceneIndex(ref) == null ? null : ref;
    }
    final beat = beatLocation(ref);
    if (beat != null) return _sceneRefs[beat.scene];
    final command = commandLocation(ref);
    if (command != null) return _sceneRefs[command.scene];
    return null;
  }

  /// 任意层级引用所属的分镜引用。
  String? beatRefOf(String ref) {
    final beat = beatLocation(ref);
    if (beat != null) return ref;
    final command = commandLocation(ref);
    if (command != null) return _beatRefs[command.scene][command.beat];
    return null;
  }

  List<String> get allRefs => [
    ..._sceneRefs,
    for (final beats in _beatRefs) ...beats,
    for (final commands in _commandRefs)
      for (final refs in commands) ...refs,
  ];

  /// 结构与作品是否逐层对齐（数量一致）。用于判断能否继续沿用现有引用。
  bool matches(EditorProject project) {
    if (_sceneRefs.length != project.scenes.length) return false;
    for (final (s, scene) in project.scenes.indexed) {
      final beats = _beatRefs[s];
      if (beats.length != scene.beats.length) return false;
      final commands = _commandRefs[s];
      if (commands.length != scene.beats.length) return false;
      for (final (b, beat) in scene.beats.indexed) {
        if (commands[b].length != beat.commands.length) return false;
      }
    }
    return true;
  }

  /// 形状可对齐时沿用引用，否则重置并让旧引用失效。
  EditorRefTable realign(EditorProject project) =>
      matches(project) ? this : reset(project);

  /// 重置为与 [project] 对齐的新引用，旧引用全部进入失效集合。
  EditorRefTable reset(EditorProject project) {
    final replaced = EditorRefTable.fromProject(project);
    return replaced._withInvalidated({..._invalidated, ...allRefs});
  }

  EditorRefTable clone() => EditorRefTable._(
    projectId: projectId,
    sceneList: [..._sceneRefs],
    beatList: [for (final beats in _beatRefs) [...beats]],
    commandList: [
      for (final commands in _commandRefs)
        [
          for (final refs in commands) [...refs],
        ],
    ],
    invalidatedRefs: {..._invalidated},
    nextSceneCount: _nextScene,
    nextBeatCount: _nextBeat,
    nextCommandCount: _nextCommand,
  );

  EditorRefTable _withInvalidated(Set<String> invalidated) {
    final bounded = invalidated.length <= _invalidatedLimit
        ? invalidated
        : invalidated.skip(invalidated.length - _invalidatedLimit).toSet();
    return EditorRefTable._(
      projectId: projectId,
      sceneList: _sceneRefs,
      beatList: _beatRefs,
      commandList: _commandRefs,
      invalidatedRefs: bounded,
      nextSceneCount: _nextScene,
      nextBeatCount: _nextBeat,
      nextCommandCount: _nextCommand,
    );
  }

  String addScene(int index) {
    final ref = 's${++_nextScene}';
    _sceneRefs.insert(index, ref);
    _beatRefs.insert(index, <String>[]);
    _commandRefs.insert(index, <List<String>>[]);
    return ref;
  }

  String addBeat(int sceneIndex, int index) {
    final ref = 'b${++_nextBeat}';
    _beatRefs[sceneIndex].insert(index, ref);
    _commandRefs[sceneIndex].insert(index, <String>[]);
    return ref;
  }

  String addCommand(int sceneIndex, int beatIndex, int index) {
    final ref = 'c${++_nextCommand}';
    _commandRefs[sceneIndex][beatIndex].insert(index, ref);
    return ref;
  }

  String removeScene(int index) {
    final ref = _sceneRefs.removeAt(index);
    final beats = _beatRefs.removeAt(index);
    final commands = _commandRefs.removeAt(index);
    _invalidate({ref, ...beats, for (final refs in commands) ...refs});
    return ref;
  }

  String removeBeat(int sceneIndex, int beatIndex) {
    final ref = _beatRefs[sceneIndex].removeAt(beatIndex);
    final commands = _commandRefs[sceneIndex].removeAt(beatIndex);
    _invalidate({ref, ...commands});
    return ref;
  }

  String removeCommand(int sceneIndex, int beatIndex, int commandIndex) {
    final ref = _commandRefs[sceneIndex][beatIndex].removeAt(commandIndex);
    _invalidate({ref});
    return ref;
  }

  void _invalidate(Set<String> refs) {
    _invalidated.addAll(refs);
    if (_invalidated.length > _invalidatedLimit) {
      final recent = _invalidated.toList()
        ..sort((a, b) => a.length == b.length ? a.compareTo(b) : a.length - b.length);
      _invalidated
        ..clear()
        ..addAll(recent.skip(recent.length - _invalidatedLimit));
    }
  }

  void moveScene(int from, int to) {
    final ref = _sceneRefs.removeAt(from);
    final beats = _beatRefs.removeAt(from);
    final commands = _commandRefs.removeAt(from);
    _sceneRefs.insert(to, ref);
    _beatRefs.insert(to, beats);
    _commandRefs.insert(to, commands);
  }

  void moveBeat(int fromScene, int fromBeat, int toScene, int toBeat) {
    final ref = _beatRefs[fromScene].removeAt(fromBeat);
    final commands = _commandRefs[fromScene].removeAt(fromBeat);
    _beatRefs[toScene].insert(toBeat, ref);
    _commandRefs[toScene].insert(toBeat, commands);
  }

  void moveCommand(
    int fromScene,
    int fromBeat,
    int fromCommand,
    int toScene,
    int toBeat,
    int toCommand,
  ) {
    final ref = _commandRefs[fromScene][fromBeat].removeAt(fromCommand);
    _commandRefs[toScene][toBeat].insert(toCommand, ref);
  }

  Map<String, Object> toJson() => {
    'version': 1,
    'projectId': projectId,
    'next': {'scene': _nextScene, 'beat': _nextBeat, 'command': _nextCommand},
    'scenes': [
      for (final (s, sceneRef) in _sceneRefs.indexed)
        {
          'ref': sceneRef,
          'beats': [
            for (final (b, beatRef) in _beatRefs[s].indexed)
              {'ref': beatRef, 'commands': _commandRefs[s][b]},
          ],
        },
    ],
    'invalidated': _invalidated.toList()..sort(),
  };

  /// 生成与 `toJson` 对应的可读文本，供会话数据落盘。
  String encode() => jsonEncode(toJson());

  static EditorRefTable decode(String source, {EditorProject? project}) {
    final data = jsonDecode(source);
    if (data is! Map<String, dynamic>) {
      throw const FormatException('引用表结构无效');
    }
    return EditorRefTable.fromJson(data, project: project);
  }

  void _assertAligned() {
    assert(
      _beatRefs.length == _sceneRefs.length &&
          _commandRefs.length == _sceneRefs.length,
    );
    for (final (s, beats) in _beatRefs.indexed) {
      assert(_commandRefs[s].length == beats.length);
    }
  }
}

/// 只读选区快照：用户在发起操作时选中的场景、分镜、指令与播放头。
///
/// 所有字段可空；只在用户消息或 `story_read` 调用时采集一次，不随播放头高频推送。
class EditorActiveContext {
  const EditorActiveContext({
    this.sceneRef,
    this.beatRef,
    this.commandRefs = const [],
    this.playheadTimeMs,
  });

  final String? sceneRef;
  final String? beatRef;
  final List<String> commandRefs;
  final int? playheadTimeMs;

  bool get isEmpty => sceneRef == null && beatRef == null && playheadTimeMs == null;

  Map<String, Object?> toJson() => {
    'sceneRef': sceneRef,
    'beatRef': beatRef,
    'commandRefs': commandRefs,
    'playheadTimeMs': playheadTimeMs,
  };

  static EditorActiveContext? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final refs = raw['commandRefs'];
    final playhead = raw['playheadTimeMs'];
    return EditorActiveContext(
      sceneRef: raw['sceneRef'] is String ? raw['sceneRef'] as String : null,
      beatRef: raw['beatRef'] is String ? raw['beatRef'] as String : null,
      commandRefs: refs is List
          ? List.unmodifiable(refs.whereType<String>())
          : const [],
      playheadTimeMs: playhead is int && playhead >= 0 ? playhead : null,
    );
  }
}

/// 授权范围：全作品，或指定的幕/分镜集合（两者取并集）。
class EditorScope {
  const EditorScope.all()
    : wholeProject = true,
      sceneRefs = const {},
      beatRefs = const {};

  const EditorScope.limited({
    this.sceneRefs = const {},
    this.beatRefs = const {},
  }) : wholeProject = false;

  final bool wholeProject;
  final Set<String> sceneRefs, beatRefs;

  bool get isEmpty => !wholeProject && sceneRefs.isEmpty && beatRefs.isEmpty;

  /// 判断某个引用（幕/分镜/指令）是否落在授权范围内。
  ///
  /// 限定某一幕时该幕下的所有分镜与指令都可写；限定分镜时只允许该分镜及其指令。
  bool allows(EditorRefTable refs, String ref) {
    if (wholeProject) return true;
    final sceneRef = refs.sceneRefOf(ref);
    if (sceneRef != null && sceneRefs.contains(sceneRef)) return true;
    final beatRef = refs.beatRefOf(ref);
    return beatRef != null && beatRefs.contains(beatRef);
  }

  Map<String, Object> toJson() => wholeProject
      ? const {'all': true}
      : {
          'sceneRefs': sceneRefs.toList()..sort(),
          'beatRefs': beatRefs.toList()..sort(),
        };

  static EditorScope fromJson(Object? raw) {
    if (raw is! Map) return const EditorScope.all();
    if (raw['all'] == true) return const EditorScope.all();
    return EditorScope.limited(
      sceneRefs: {
        for (final ref in raw['sceneRefs'] as List? ?? const [])
          if (ref is String) ref,
      },
      beatRefs: {
        for (final ref in raw['beatRefs'] as List? ?? const [])
          if (ref is String) ref,
      },
    );
  }
}

enum SessionPermissionLevel { readOnly, readWrite }

/// 会话权限：读写级别与图片外发、附件、导入目录的显式授权。
class SessionPermission {
  const SessionPermission.readOnly({
    this.allowImageEgress = false,
    this.allowedAttachmentRefs = const {},
    this.allowedImportDirs = const {},
  }) : level = SessionPermissionLevel.readOnly;

  const SessionPermission.readWrite({
    this.allowImageEgress = false,
    this.allowedAttachmentRefs = const {},
    this.allowedImportDirs = const {},
  }) : level = SessionPermissionLevel.readWrite;

  final SessionPermissionLevel level;
  final bool allowImageEgress;
  final Set<String> allowedAttachmentRefs;
  final Set<String> allowedImportDirs;

  bool get canWrite => level == SessionPermissionLevel.readWrite;

  bool allowsAttachment(String ref) => allowedAttachmentRefs.contains(ref);

  static final _windowsDrivePrefix = RegExp(r'^[a-zA-Z]:/');

  /// 磁盘路径必须落在授权导入目录内，规范化分隔符并拦截 `..` 路径段与目录前缀逃逸。
  bool allowsImportPath(String path) {
    final normalized = _normalizeImportPath(path);
    if (normalized == null) return false;
    final targetIsWindowsStyle =
        _windowsDrivePrefix.hasMatch(normalized) || path.startsWith(r'\\');
    for (final dir in allowedImportDirs) {
      final base = _normalizeImportPath(dir);
      if (base == null) continue;
      final baseIsWindowsStyle =
          _windowsDrivePrefix.hasMatch(base) || dir.startsWith(r'\\');
      final caseInsensitive =
          Platform.isWindows || targetIsWindowsStyle || baseIsWindowsStyle;
      final compareTarget = caseInsensitive
          ? normalized.toLowerCase()
          : normalized;
      final compareBase = caseInsensitive ? base.toLowerCase() : base;
      if (compareBase == '/' ||
          (_windowsDrivePrefix.hasMatch(compareBase) &&
              compareBase.length == 3)) {
        if (compareTarget.startsWith(compareBase)) return true;
        continue;
      }
      if (compareTarget == compareBase ||
          compareTarget.startsWith('$compareBase/')) {
        return true;
      }
    }
    return false;
  }

  /// 规范化导入路径：统一分隔符、折叠重复斜杠、移除 `.` 段，并拒绝 null 字节与 `..` 段。
  static String? _normalizeImportPath(String raw) {
    if (raw.isEmpty || raw.contains('\u0000')) return null;
    final replaced = raw.replaceAll(r'\', '/');
    final isUnc =
        replaced.startsWith('//') &&
        (Platform.isWindows || raw.startsWith(r'\\'));
    final hasDrive = _windowsDrivePrefix.hasMatch(replaced);
    final segments = replaced.split('/');
    final normalized = <String>[];
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.') continue;
      // 仅拦截真正的父目录跳转段，不误伤包含双点的合法文件名（如 a..b.png）。
      if (segment == '..') return null;
      normalized.add(segment);
    }
    if (hasDrive) {
      if (normalized.isEmpty) return null;
      final drive = normalized.first;
      if (drive.length != 2 || drive[1] != ':') return null;
      if (normalized.length == 1) return '$drive/';
      return normalized.join('/');
    }
    if (isUnc) {
      if (normalized.length < 2) return null;
      return '//${normalized.join('/')}';
    }
    if (replaced.startsWith('/')) {
      return normalized.isEmpty ? '/' : '/${normalized.join('/')}';
    }
    if (normalized.isEmpty) return null;
    return normalized.join('/');
  }

  Map<String, Object> toJson() => {
    'level': level.name,
    'allowImageEgress': allowImageEgress,
    'allowedAttachmentRefs': allowedAttachmentRefs.toList()..sort(),
    'allowedImportDirs': allowedImportDirs.toList()..sort(),
  };

  static SessionPermission fromJson(Object? raw) {
    if (raw is! Map) return const SessionPermission.readOnly();
    final write = raw['level'] == SessionPermissionLevel.readWrite.name;
    return write
        ? SessionPermission.readWrite(
            allowImageEgress: raw['allowImageEgress'] == true,
            allowedAttachmentRefs: {
              for (final ref in raw['allowedAttachmentRefs'] as List? ?? const [])
                if (ref is String) ref,
            },
            allowedImportDirs: {
              for (final dir in raw['allowedImportDirs'] as List? ?? const [])
                if (dir is String) dir,
            },
          )
        : SessionPermission.readOnly(
            allowImageEgress: raw['allowImageEgress'] == true,
            allowedAttachmentRefs: {
              for (final ref in raw['allowedAttachmentRefs'] as List? ?? const [])
                if (ref is String) ref,
            },
            allowedImportDirs: {
              for (final dir in raw['allowedImportDirs'] as List? ?? const [])
                if (dir is String) dir,
            },
          );
  }
}

/// 用户显式授权给会话的附件（理解参考、生图参考、直接采用或原稿）。
///
/// 只保留内存中的字节；序列化时不包含内容，避免会话数据复制作品素材。
class EditorAttachment {
  const EditorAttachment({
    required this.ref,
    required this.name,
    required this.bytes,
    this.purpose = 'reference',
    this.mediaType = '',
    this.targetSceneRef,
    this.targetBeatRef,
    this.originalSentence = '',
    this.confirmedText = '',
    this.note = '',
  });

  final String ref, name;
  final Uint8List bytes;

  /// `reference`（理解参考）、`imageGen`（生图参考）、`adopt`（直接采用）、`source`（原稿）。
  final String purpose;
  final String mediaType;
  final String? targetSceneRef, targetBeatRef;
  final String originalSentence, confirmedText, note;

  String get extension => name.contains('.')
      ? name.split('.').last.toLowerCase()
      : '';

  bool get isImage =>
      mediaType.startsWith('image/') || imageFormats.containsKey(extension);

  bool get isAudio =>
      mediaType.startsWith('audio/') || audioFormats.containsKey(extension);

  bool get isText => mediaType.startsWith('text/') || _textExtensions.contains(extension);

  static const _textExtensions = {'txt', 'md', 'json', 'csv', 'log'};

  int get sizeBytes => bytes.length;

  Map<String, Object?> toJson() => {
    'ref': ref,
    'name': name,
    'purpose': purpose,
    'mediaType': mediaType,
    'sizeBytes': sizeBytes,
    'targetSceneRef': targetSceneRef,
    'targetBeatRef': targetBeatRef,
    'originalSentence': originalSentence,
    'confirmedText': confirmedText,
    'note': note,
  };
}

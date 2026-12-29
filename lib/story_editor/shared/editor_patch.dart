import 'dart:convert';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/command_catalog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:arknights_story_player/story_player/script.dart';

/// 统一的工具错误。所有 [EditorPatch] 与工作区服务对外只抛这一种异常，
/// MCP/Agent 按 [code] 决定重试还是重新读取，不需要解析 message 文本。
class EditorToolError implements Exception {
  const EditorToolError({
    required this.code,
    required this.message,
    this.location,
    this.retryable = false,
    this.suggestedAction = '',
    this.failedOpIndex,
    this.details = const {},
  });

  final String code;
  final String message;
  final String? location;
  final bool retryable;
  final String suggestedAction;
  final int? failedOpIndex;
  final Map<String, Object?> details;

  static const revisionConflict = 'REVISION_CONFLICT';
  static const assetMissing = 'ASSET_MISSING';
  static const routeUnreachable = 'ROUTE_UNREACHABLE';
  static const invalidOperation = 'INVALID_OPERATION';
  static const permissionDenied = 'PERMISSION_DENIED';
  static const requestIdConflict = 'REQUEST_ID_CONFLICT';
  static const quotaExceeded = 'QUOTA_EXCEEDED';
  static const staleReference = 'STALE_REFERENCE';
  static const sessionRevoked = 'SESSION_REVOKED';
  static const originalModified = 'ORIGINAL_MODIFIED';
  static const originalDeleted = 'ORIGINAL_DELETED';
  static const unsupportedAsset = 'UNSUPPORTED_ASSET';

  EditorToolError copyWith({int? failedOpIndex, String? location}) =>
      EditorToolError(
        code: code,
        message: message,
        location: location ?? this.location,
        retryable: retryable,
        suggestedAction: suggestedAction,
        failedOpIndex: failedOpIndex ?? this.failedOpIndex,
        details: details,
      );

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    'location': location,
    'retryable': retryable,
    'suggestedAction': suggestedAction,
    'failedOpIndex': failedOpIndex,
    if (details.isNotEmpty) 'details': details,
  };

  @override
  String toString() => 'EditorToolError($code): $message';
}

/// 媒体文件探测结果。
class EditorMediaInfo {
  const EditorMediaInfo({
    required this.kind,
    required this.mime,
    required this.extension,
    this.width = 0,
    this.height = 0,
  });

  final String kind, mime, extension;
  final int width, height;

  bool get isImage => imageFormats.containsKey(extension);
  bool get isAudio => audioFormats.containsKey(extension);
}

/// 通过文件魔数确认素材类型，不信任扩展名。
class EditorMediaProbe {
  const EditorMediaProbe._();

  static EditorMediaInfo? inspect(Uint8List bytes) {
    final png = _png(bytes);
    if (png != null) return png;
    final jpeg = _jpeg(bytes);
    if (jpeg != null) return jpeg;
    final webp = _webp(bytes);
    if (webp != null) return webp;
    final wav = _wav(bytes);
    if (wav != null) return wav;
    final ogg = _ogg(bytes);
    if (ogg != null) return ogg;
    final m4a = _m4a(bytes);
    if (m4a != null) return m4a;
    final mp3 = _mp3(bytes);
    if (mp3 != null) return mp3;
    return null;
  }

  /// 核验文件魔数与图片宽高。扩展名由调用方按 [EditorMediaInfo.extension] 规范化，
  /// 因此不拒绝无扩展名或后缀与魔数不一致的显示名。
  static EditorMediaInfo require(Uint8List bytes, String name) {
    final info = inspect(bytes);
    if (info == null) {
      throw const EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: '文件魔数不在支持范围（PNG/JPEG/WebP/MP3/WAV/M4A/OGG）',
        suggestedAction: '换用受支持的图片或音频文件',
      );
    }
    if (info.isImage && (info.width <= 0 || info.height <= 0)) {
      throw EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: '无法读取图片宽高',
        suggestedAction: '重新导出或换用其他图片文件',
        details: {'kind': info.kind, 'width': info.width, 'height': info.height},
      );
    }
    return info;
  }


  static int _u16(Uint8List b, int offset, [bool little = false]) =>
      little
      ? b[offset] | (b[offset + 1] << 8)
      : (b[offset] << 8) | b[offset + 1];

  static int _u32(Uint8List b, int offset) =>
      (b[offset] << 24) |
      (b[offset + 1] << 16) |
      (b[offset + 2] << 8) |
      b[offset + 3];

  static EditorMediaInfo? _png(Uint8List b) {
    if (b.length < 24) return null;
    const sig = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    for (var i = 0; i < sig.length; i++) {
      if (b[i] != sig[i]) return null;
    }
    return EditorMediaInfo(
      kind: 'png',
      mime: 'image/png',
      extension: 'png',
      width: _u32(b, 16),
      height: _u32(b, 20),
    );
  }

  static EditorMediaInfo? _jpeg(Uint8List b) {
    if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
    var i = 2;
    while (i + 9 < b.length) {
      if (b[i] != 0xFF) {
        i++;
        continue;
      }
      final marker = b[i + 1];
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        i += 2;
        continue;
      }
      if (i + 3 >= b.length) break;
      final length = _u16(b, i + 2);
      if (length < 2) break;
      final isSof =
          (marker >= 0xC0 && marker <= 0xC3) ||
          (marker >= 0xC5 && marker <= 0xC7) ||
          (marker >= 0xC9 && marker <= 0xCB) ||
          (marker >= 0xCD && marker <= 0xCF);
      if (isSof) {
        if (i + 8 >= b.length) break;
        return EditorMediaInfo(
          kind: 'jpeg',
          mime: 'image/jpeg',
          extension: 'jpg',
          width: _u16(b, i + 7),
          height: _u16(b, i + 5),
        );
      }
      i += 2 + length;
    }
    return const EditorMediaInfo(
      kind: 'jpeg',
      mime: 'image/jpeg',
      extension: 'jpg',
    );
  }

  static bool _tag(Uint8List b, int offset, String tag) {
    if (offset + tag.length > b.length) return false;
    for (var i = 0; i < tag.length; i++) {
      if (b[offset + i] != tag.codeUnitAt(i)) return false;
    }
    return true;
  }

  static EditorMediaInfo? _webp(Uint8List b) {
    if (b.length < 30 || !_tag(b, 0, 'RIFF') || !_tag(b, 8, 'WEBP')) {
      return null;
    }
    if (_tag(b, 12, 'VP8X')) {
      final width = 1 + (b[24] | (b[25] << 8) | (b[26] << 16));
      final height = 1 + (b[27] | (b[28] << 8) | (b[29] << 16));
      return EditorMediaInfo(
        kind: 'webp',
        mime: 'image/webp',
        extension: 'webp',
        width: width,
        height: height,
      );
    }
    if (_tag(b, 12, 'VP8L') && b.length >= 25 && b[20] == 0x2F) {
      final bits = b[21] | (b[22] << 8) | (b[23] << 16) | (b[24] << 24);
      return EditorMediaInfo(
        kind: 'webp',
        mime: 'image/webp',
        extension: 'webp',
        width: (bits & 0x3FFF) + 1,
        height: ((bits >> 14) & 0x3FFF) + 1,
      );
    }
    if (_tag(b, 12, 'VP8 ') &&
        b.length >= 30 &&
        b[23] == 0x9D &&
        b[24] == 0x01 &&
        b[25] == 0x2A) {
      return EditorMediaInfo(
        kind: 'webp',
        mime: 'image/webp',
        extension: 'webp',
        width: _u16(b, 26, true) & 0x3FFF,
        height: _u16(b, 28, true) & 0x3FFF,
      );
    }
    return const EditorMediaInfo(
      kind: 'webp',
      mime: 'image/webp',
      extension: 'webp',
    );
  }

  static EditorMediaInfo? _wav(Uint8List b) {
    if (b.length < 12 || !_tag(b, 0, 'RIFF') || !_tag(b, 8, 'WAVE')) {
      return null;
    }
    return const EditorMediaInfo(
      kind: 'wav',
      mime: 'audio/wav',
      extension: 'wav',
    );
  }

  static EditorMediaInfo? _ogg(Uint8List b) {
    if (b.length < 4 || !_tag(b, 0, 'OggS')) return null;
    return const EditorMediaInfo(
      kind: 'ogg',
      mime: 'audio/ogg',
      extension: 'ogg',
    );
  }

  static EditorMediaInfo? _m4a(Uint8List b) {
    if (b.length < 12 || !_tag(b, 4, 'ftyp')) return null;
    return const EditorMediaInfo(
      kind: 'm4a',
      mime: 'audio/mp4',
      extension: 'm4a',
    );
  }

  static EditorMediaInfo? _mp3(Uint8List b) {
    if (b.length < 3) return null;
    if (_tag(b, 0, 'ID3')) {
      return const EditorMediaInfo(
        kind: 'mp3',
        mime: 'audio/mpeg',
        extension: 'mp3',
      );
    }
    if (b[0] == 0xFF && (b[1] & 0xE0) == 0xE0) {
      return const EditorMediaInfo(
        kind: 'mp3',
        mime: 'audio/mpeg',
        extension: 'mp3',
      );
    }
    return null;
  }
}

/// 一次批量编辑的结果。
class EditorPatchResult {
  const EditorPatchResult({
    required this.project,
    required this.refs,
    required this.dryRun,
    required this.tempRefs,
    required this.attachedAssets,
    required this.warnings,
    required this.changes,
    required this.affectedRefs,
    required this.affectedScenes,
    required this.removedRefs,
  });

  final EditorProject project;
  final EditorRefTable refs;
  final bool dryRun;

  /// 批次内 `tempRef` → 实际稳定引用的映射。
  final Map<String, String> tempRefs;

  /// 本批次新建、需由工作区随提交落盘的素材。
  final Map<String, EditorAsset> attachedAssets;
  final List<String> warnings;

  /// 每个操作的结构化摘要，用于 diff 与审计。
  final List<Map<String, Object?>> changes;
  final List<String> affectedRefs;
  final List<String> affectedScenes;
  final List<String> removedRefs;

  Map<String, Object?> get diff => {
    'dryRun': dryRun,
    'opCount': changes.length,
    'affectedScenes': affectedScenes,
    'affectedRefs': affectedRefs,
    'removedRefs': removedRefs,
    'attachedAssets': [
      for (final asset in attachedAssets.values)
        {'key': asset.key, 'name': asset.name, 'bytes': asset.bytes.length},
    ],
    'warnings': warnings,
    'changes': changes,
  };
}

/// 把 `story_patch` 指令列表应用到作品与引用表的内存副本。
///
/// 纯函数：不读写磁盘，不修改传入的 [project] 与 [refs]；任一步失败抛出
/// [EditorToolError] 并携带 `failedOpIndex`，调用方看到的仍是应用前的状态。
class EditorPatch {
  const EditorPatch._();

  static EditorPatchResult apply({
    required EditorProject project,
    required EditorRefTable refs,
    required Object? operations,
    bool dryRun = false,
    EditorScope? scope,
    int assetLimit = maxProjectBytes,
    Map<String, EditorAsset> stagedAssets = const {},
    Map<String, EditorAsset> availableAssets = const {},
    Map<String, String> attachmentAssetKeys = const {},
  }) {
    final ops = _decodeOperations(operations);
    final draft = _Draft(
      project: project,
      refs: refs.clone(),
      scope: scope,
      assetLimit: assetLimit,
      stagedAssets: stagedAssets,
      availableAssets: availableAssets,
      attachmentAssetKeys: attachmentAssetKeys,
    );
    for (final (index, raw) in ops.indexed) {
      try {
        draft.applyOp(index, raw);
      } on EditorToolError catch (error) {
        throw error.copyWith(failedOpIndex: error.failedOpIndex ?? index);
      } on FormatException catch (error) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: error.message,
          failedOpIndex: index,
        );
      }
    }
    return draft.build(dryRun: dryRun);
  }

  static List<Map<String, Object?>> _decodeOperations(Object? operations) {
    var raw = operations;
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } on FormatException catch (error) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: 'operations 不是有效 JSON：${error.message}',
        );
      }
    }
    if (raw is! List) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'operations 必须是操作数组',
      );
    }
    return [
      for (final (index, item) in raw.indexed)
        if (item is Map)
          Map<String, Object?>.from(item)
        else
          throw EditorToolError(
            code: EditorToolError.invalidOperation,
            message: '第 ${index + 1} 个操作不是对象',
            failedOpIndex: index,
          ),
    ];
  }
}

class _SceneNode {
  _SceneNode(this.title, this.marker, this.beats);
  String title;
  EditorMarker marker;
  final List<_BeatNode> beats;
}

class _BeatNode {
  _BeatNode(this.title, this.marker, this.commands);
  String title;
  EditorMarker marker;
  List<EditCommand> commands;
}

class _Draft {
  _Draft({
    required this.project,
    required this.refs,
    required this.scope,
    required this.assetLimit,
    required this.stagedAssets,
    required this.availableAssets,
    required this.attachmentAssetKeys,
  }) : title = project.title,
       assets = {...project.assets} {
    for (final scene in project.scenes) {
      nodes.add(
        _SceneNode(scene.title, scene.marker, [
          for (final beat in scene.beats)
            _BeatNode(beat.title, beat.marker, [...beat.commands]),
        ]),
      );
    }
  }

  final EditorProject project;
  final EditorRefTable refs;
  final EditorScope? scope;
  final int assetLimit;
  final Map<String, EditorAsset> stagedAssets;
  late int _usedBytes =
      project.assetBytes + project.additionalAssetBytes(stagedAssets);
  final Map<String, EditorAsset> availableAssets;
  final Map<String, String> attachmentAssetKeys;
  String title;
  final List<_SceneNode> nodes = [];
  final Map<String, EditorAsset> assets;
  final Map<String, EditorAsset> attachedAssets = {};
  final Map<String, String> tempRefs = {};
  final List<String> warnings = [];
  final List<Map<String, Object?>> changes = [];
  final Set<String> affectedRefs = {};
  final Set<String> affectedScenes = {};
  final List<String> removedRefs = [];

  void _requireProjectScope(String op) {
    final current = scope;
    if (current != null && !current.wholeProject) {
      throw EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '「$op」需要全作品授权范围',
        suggestedAction: '让用户把会话范围设为全作品后再执行',
      );
    }
  }

  void _requireScopeRef(String op, String ref) {
    final current = scope;
    if (current == null || current.wholeProject) return;
    if (!current.allows(refs, ref)) {
      throw EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '引用 $ref 不在当前会话授权范围内',
        location: ref,
        suggestedAction: '请求用户扩大授权范围或改在授权范围内操作',
      );
    }
  }

  String _resolve(Object? raw, {required String field}) {
    if (raw is! String || raw.trim().isEmpty) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '缺少必填字段 $field',
      );
    }
    final value = raw.trim();
    final mapped = tempRefs[value] ?? value;
    if (!refs.isValid(mapped)) {
      final invalidated = refs.invalidated.contains(mapped);
      throw EditorToolError(
        code: EditorToolError.staleReference,
        message: invalidated
            ? '引用 $value 已失效（对象已删除或引用表已重置）'
            : '引用 $value 不存在',
        location: value,
        suggestedAction: '调用 story_read 重新读取最新引用',
      );
    }
    return mapped;
  }

  String _optionalRef(Object? raw) =>
      raw == null || (raw is String && raw.trim().isEmpty)
          ? ''
          : _resolve(raw, field: 'ref');

  void _touchRef(String ref) {
    affectedRefs.add(ref);
    final sceneRef = refs.sceneRefOf(ref);
    if (sceneRef != null) affectedScenes.add(sceneRef);
  }

  void applyOp(int index, Map<String, Object?> op) {
    final name = op['op'];
    if (name is! String) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '操作缺少 op 字段',
      );
    }
    switch (name) {
      case 'set_metadata':
        _requireProjectScope(name);
        _setMetadata(op);
      case 'insert_scene':
        _insertScene(op);
      case 'insert_beat':
        _insertBeat(op);
      case 'insert_commands':
        _insertCommands(op);
      case 'update_args':
        _updateArgs(op);
      case 'replace_command':
        _replaceCommand(op);
      case 'replace_raw':
        _replaceRaw(op);
      case 'move':
        _move(op);
      case 'duplicate':
        _duplicate(op);
      case 'remove':
        _remove(op);
      case 'set_marker':
        _setMarker(op);
      case 'import_script':
        _importScript(op);
      case 'insert_dialogues':
        _insertDialogues(op);
      case 'attach_asset':
        _attachAsset(op);
      case 'replace_asset':
        _replaceAsset(op);
      case 'rename_asset':
        _renameAsset(op);
      case 'rename':
        _rename(op);
      default:
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '未知操作：$name',
        );
    }
    changes.add({
      'index': index,
      'op': name,
      'affectedRefs': List<String>.of(_lastOpRefs),
    });
  }

  final List<String> _lastOpRefs = [];

  void _beginOp(String ref) {
    _lastOpRefs
      ..clear()
      ..add(ref);
    _touchRef(ref);
  }
  // ---- 作品与结构 ----

  void _setMetadata(Map<String, Object?> op) {
    final args = op['args'] is Map ? op['args'] as Map : null;
    final topTitle = op['title'];
    final rawTitle = topTitle is String && topTitle.trim().isNotEmpty
        ? topTitle
        : args?['title'];
    final next = rawTitle is String && rawTitle.trim().isNotEmpty
        ? rawTitle.trim()
        : null;
    final hasUnsupported =
        op.containsKey('description') ||
        args?.containsKey('description') == true;
    if (next == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: hasUnsupported
            ? 'set_metadata 不支持写入 description，当前仅支持非空 title'
            : 'set_metadata 需要非空 title',
      );
    }
    title = next;
    if (hasUnsupported) {
      warnings.add('set_metadata 不支持持久化字段 description，已忽略该字段');
    }
    _lastOpRefs
      ..clear()
      ..add('title');
  }

  void _rename(Map<String, Object?> op) {
    final ref = _resolve(
      op['ref'] ?? op['sceneRef'] ?? op['beatRef'],
      field: 'ref',
    );
    _requireScopeRef('rename', ref);
    final rawTitle = op['title'];
    if (rawTitle is! String || rawTitle.trim().isEmpty) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'rename 需要非空 title',
        location: ref,
      );
    }
    final nextTitle = rawTitle.trim();
    final sceneIndex = refs.sceneIndex(ref);
    if (sceneIndex != null) {
      nodes[sceneIndex].title = nextTitle;
      _beginOp(ref);
      return;
    }
    final beat = refs.beatLocation(ref);
    if (beat != null) {
      nodes[beat.scene].beats[beat.beat].title = nextTitle;
      _beginOp(ref);
      return;
    }
    throw EditorToolError(
      code: EditorToolError.invalidOperation,
      message: '重命名仅支持幕或分镜引用',
      location: ref,
    );
  }

  void _insertScene(Map<String, Object?> op) {
    _requireProjectScope('insert_scene');
    final insertAt = _resolveInsertIndex(
      length: nodes.length,
      op: op,
      kind: 'scene',
      allowEmpty: true,
    );
    final sceneTitle = _stringOr(op['title'], '新分镜');
    final sceneRef = refs.addScene(insertAt);
    final beatTitle = _stringOr(op['beatTitle'], '空分镜');
    final beatRef = refs.addBeat(insertAt, 0);
    nodes.insert(
      insertAt,
      _SceneNode(sceneTitle, const EditorMarker(), [
        _BeatNode(beatTitle, const EditorMarker(), []),
      ]),
    );
    _registerTemp(op, 'sceneRef', sceneRef);
    final beatTemp = op['beatTempRef'];
    if (beatTemp is String && beatTemp.trim().isNotEmpty) {
      tempRefs[beatTemp.trim()] = beatRef;
    }
    _beginOp(sceneRef);
    affectedRefs.add(beatRef);
    _lastOpRefs.add(beatRef);
  }

  void _insertBeat(Map<String, Object?> op) {
    final sceneRef = _resolve(op['sceneRef'], field: 'sceneRef');
    _requireScopeRef('insert_beat', sceneRef);
    final sceneIndex = refs.sceneIndex(sceneRef);
    if (sceneIndex == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$sceneRef 不是幕引用',
        location: sceneRef,
      );
    }
    final scene = nodes[sceneIndex];
    final insertAt = _resolveInsertIndex(
      length: scene.beats.length,
      op: op,
      kind: 'beat',
      sceneIndex: sceneIndex,
      allowEmpty: true,
    );
    final beatRef = refs.addBeat(sceneIndex, insertAt);
    scene.beats.insert(
      insertAt,
      _BeatNode(
        _stringOr(op['title'], _stringOr(op['beatTitle'], '新分镜')),
        const EditorMarker(),
        [],
      ),
    );
    _registerTemp(op, 'beatRef', beatRef);
    _beginOp(beatRef);
    affectedScenes.add(sceneRef);
  }

  void _insertCommands(Map<String, Object?> op) {
    final rawBeat = op['beatRef'];
    final inferFromAnchor =
        rawBeat == null || (rawBeat is String && rawBeat.trim().isEmpty);
    String beatRef;
    if (inferFromAnchor) {
      String? resolveAnchorBeat(Object? raw) {
        if (raw is! String || raw.trim().isEmpty) return null;
        final String anchorRef;
        try {
          anchorRef = _resolve(raw, field: 'anchor');
        } on EditorToolError {
          // 锚点不是有效指令引用时视为未提供，最终仍按缺少 beatRef 报错。
          return null;
        }
        final location = refs.commandLocation(anchorRef);
        if (location == null) return null;
        return refs.beatRefAt(location.scene, location.beat);
      }

      final afterBeat = resolveAnchorBeat(op['after']);
      final beforeBeat = resolveAnchorBeat(op['before']);
      if (afterBeat != null && beforeBeat != null && afterBeat != beforeBeat) {
        throw const EditorToolError(
          code: EditorToolError.invalidOperation,
          message: 'before 与 after 锚点不在同一分镜，无法反查 beatRef',
        );
      }
      beatRef = afterBeat ?? beforeBeat ?? _resolve(rawBeat, field: 'beatRef');
    } else {
      beatRef = _resolve(rawBeat, field: 'beatRef');
    }
    _requireScopeRef('insert_commands', beatRef);
    final location = refs.beatLocation(beatRef);
    if (location == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$beatRef 不是分镜引用',
        location: beatRef,
      );
    }
    final beat = nodes[location.scene].beats[location.beat];
    final insertAt = _resolveInsertIndex(
      length: beat.commands.length,
      op: op,
      kind: 'command',
      sceneIndex: location.scene,
      beatIndex: location.beat,
      allowEmpty: true,
    );
    final rawCommands = op['commands'];
    if (rawCommands is! List || rawCommands.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'insert_commands 需要非空 commands 数组',
      );
    }
    final parsed = [
      for (final entry in rawCommands) _buildCommand(entry),
    ];
    final created = <String>[];
    for (final (offset, command) in parsed.indexed) {
      final at = insertAt + offset;
      beat.commands.insert(at, command);
      created.add(refs.addCommand(location.scene, location.beat, at));
    }
    _beginOp(created.first);
    _lastOpRefs
      ..clear()
      ..addAll(created);
    _touchRef(beatRef);
    _registerTempList(op, 'commandRefs', created);
  }

  void _updateArgs(Map<String, Object?> op) {
    final commandRef = _resolve(op['ref'] ?? op['commandRef'], field: 'ref');
    _requireScopeRef('update_args', commandRef);
    final location = refs.commandLocation(commandRef);
    if (location == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$commandRef 不是指令引用',
        location: commandRef,
      );
    }
    final beat = nodes[location.scene].beats[location.beat];
    final command = beat.commands[location.command];
    if (command.raw != null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令 $commandRef 以原文形式保存，无法按参数更新',
        location: commandRef,
        suggestedAction: '改用 replace_raw 或 replace_command',
      );
    }
    final changesMap = _argsMap(op['args']);
    final unset = {
      for (final key in op['unset'] as List? ?? const [])
        if (key is String && key.isNotEmpty) key,
    };
    final merged = <String, String>{...command.args};
    for (final entry in changesMap.entries) {
      final value = entry.value;
      if (value == null) {
        merged.remove(entry.key);
      } else {
        merged[entry.key] = value;
      }
    }
    for (final key in unset) {
      merged.remove(key);
    }
    final next = EditCommand(command.tag, EditCommand.normalizeArgs(merged));
    beat.commands[location.command] = next;
    _beginOp(commandRef);
  }

  String beatRefAt(({int scene, int beat, int command}) location) =>
      refs.beatRefAt(location.scene, location.beat) ?? '';

  void _replaceCommand(Map<String, Object?> op) {
    final commandRef = _resolve(op['ref'] ?? op['commandRef'], field: 'ref');
    _requireScopeRef('replace_command', commandRef);
    final location = refs.commandLocation(commandRef);
    if (location == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$commandRef 不是指令引用',
        location: commandRef,
      );
    }
    final tag = (op['name'] ?? op['tag']);
    if (tag is! String || tag.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'replace_command 需要 name',
      );
    }
    final name = tag.trim().toLowerCase();
    if (!editorFields.containsKey(name)) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令 $name 没有结构化字段，只能用 replace_raw 替换',
        location: commandRef,
      );
    }
    final args = _argsMap(op['args']);
    final filtered = <String, String>{};
    for (final entry in args.entries) {
      if (entry.value != null) filtered[entry.key] = entry.value!;
    }
    final replacement = EditCommand(name, EditCommand.normalizeArgs(filtered));
    nodes[location.scene].beats[location.beat].commands[location.command] =
        replacement;
    _beginOp(commandRef);
  }

  void _replaceRaw(Map<String, Object?> op) {
    final commandRef = _resolve(op['ref'] ?? op['commandRef'], field: 'ref');
    _requireScopeRef('replace_raw', commandRef);
    final location = refs.commandLocation(commandRef);
    if (location == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$commandRef 不是指令引用',
        location: commandRef,
      );
    }
    final raw = op['raw'];
    if (raw is! String || raw.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'replace_raw 需要 raw 文本',
      );
    }
    final replacement = _buildRawCommand(raw);
    nodes[location.scene].beats[location.beat].commands[location.command] =
        replacement;
    _beginOp(commandRef);
  }

  EditCommand _buildRawCommand(String raw) {
    final commands = StoryScript.parse(raw).commands;
    if (commands.length != 1) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '原文必须恰好解析为一条指令，实际 ${commands.length} 条',
      );
    }
    final parsed = commands.single;
    final fields = editorFields[parsed.tag];
    final hasEmptyValue = parsed.args.values.any((value) => value.isEmpty);
    final canStructure =
        fields != null &&
        !hasEmptyValue &&
        (parsed.tag == 'dialogue' || parsed.text.isEmpty);
    // 含未知参数键或空值参数时保留原文，避免重新生成时丢参数。
    final unknownKey =
        fields != null &&
        parsed.args.keys.any(
          (key) => !fields.$2.any((field) => field.key == key.toLowerCase()),
        );
    if (canStructure && !unknownKey) {
      return EditCommand.fromScript(parsed);
    }
    return EditCommand(parsed.tag, const {}, raw.trim());
  }

  EditCommand _buildCommand(Object? entry) {
    if (entry is String) {
      final command = _buildRawCommand(entry);
      if (command.raw != null) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '字符串指令无法解析为可执行的结构化指令：${entry.trim()}',
          suggestedAction:
              '改用 {tag, args} 结构化对象；若确需原样保留文本，请显式传入 {raw: "..."}',
        );
      }
      return command;
    }
    if (entry is! Map) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令条目必须是原文或 {name, args} 对象',
      );
    }
    if (entry['raw'] is String) return _buildRawCommand(entry['raw'] as String);
    final tag = entry['name'] ?? entry['tag'];
    if (tag is! String || tag.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令条目缺少 name',
      );
    }
    final name = tag.trim().toLowerCase();
    if (!editorFields.containsKey(name)) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令 $name 没有结构化字段，请用 raw 原文或字符串条目',
      );
    }
    final args = _argsMap(entry['args']);
    final known = {
      for (final field in editorFields[name]!.$2) field.key,
    };
    final unknown = args.keys.where((key) => !known.contains(key)).toList();
    if (unknown.isNotEmpty) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '指令 $name 不支持参数 ${unknown.join(', ')}',
        suggestedAction: '使用 raw 原文保留未知参数，或查阅指令目录',
      );
    }
    final values = <String, String>{};
    for (final entry in args.entries) {
      if (entry.value != null) values[entry.key] = entry.value!;
    }
    return EditCommand(name, EditCommand.normalizeArgs(values));
  }

  /// 把参数值规范成字符串；`null` 表示显式移除。
  Map<String, String?> _argsMap(Object? raw) {
    if (raw == null) return const {};
    if (raw is! Map) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'args 必须是对象',
      );
    }
    return {
      for (final entry in raw.entries)
        entry.key.toString(): switch (entry.value) {
          null => null,
          final bool value => value ? 'true' : 'false',
          final num value =>
            value is int || value == value.roundToDouble()
                ? value.toInt().toString()
                : value.toString(),
          _ => entry.value.toString(),
        },
    };
  }

  // ---- 移动 / 复制 / 删除 / 标记 ----

  void _move(Map<String, Object?> op) {
    final ref = _resolve(op['ref'], field: 'ref');
    _requireScopeRef('move', ref);
    if (refs.sceneIndex(ref) != null) {
      _moveScene(ref, op);
      return;
    }
    final beat = refs.beatLocation(ref);
    if (beat != null) {
      _moveBeat(ref, beat, op);
      return;
    }
    final command = refs.commandLocation(ref);
    if (command != null) {
      _moveCommand(ref, command, op);
      return;
    }
    throw EditorToolError(
      code: EditorToolError.staleReference,
      message: '引用 $ref 不存在',
      location: ref,
    );
  }

  void _moveScene(String ref, Map<String, Object?> op) {
    final from = refs.sceneIndex(ref)!;
    final target = _resolveMoveTarget(
      op: op,
      currentIndex: from,
      currentScene: from,
      containerScene: null,
      kind: 'scene',
      containerLength: nodes.length,
    );
    if (target == from) {
      _beginOp(ref);
      return;
    }
    final node = nodes.removeAt(from);
    refs.moveScene(from, target);
    nodes.insert(target, node);
    _beginOp(ref);
    affectedScenes.add(ref);
  }

  void _moveBeat(
    String ref,
    ({int scene, int beat}) location,
    Map<String, Object?> op,
  ) {
    final parentRef = _optionalRef(op['parent'] ?? op['sceneRef']);
    int targetScene;
    if (parentRef.isEmpty) {
      targetScene = location.scene;
    } else {
      _requireScopeRef('move', parentRef);
      final sceneIndex = refs.sceneIndex(parentRef);
      if (sceneIndex == null) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '父节点 $parentRef 不是幕引用',
          location: parentRef,
        );
      }
      targetScene = sceneIndex;
    }
    final target = _resolveMoveTarget(
      op: op,
      currentIndex: location.beat,
      currentScene: location.scene,
      containerScene: targetScene,
      kind: 'beat',
      containerLength: nodes[targetScene].beats.length,
    );
    if (targetScene == location.scene && target == location.beat) {
      _beginOp(ref);
      return;
    }
    final beatNode = nodes[location.scene].beats.removeAt(location.beat);
    refs.moveBeat(location.scene, location.beat, targetScene, target);
    nodes[targetScene].beats.insert(target, beatNode);
    _beginOp(ref);
    affectedScenes.add(refs.sceneRefAt(targetScene)!);
  }

  void _moveCommand(
    String ref,
    ({int scene, int beat, int command}) location,
    Map<String, Object?> op,
  ) {
    final parentRaw = op['parent'] ?? op['beatRef'];
    String parentBeatRef;
    if (parentRaw == null) {
      parentBeatRef = refs.beatRefAt(location.scene, location.beat)!;
    } else {
      parentBeatRef = _resolve(parentRaw, field: 'parent');
      _requireScopeRef('move', parentBeatRef);
    }
    final parentLocation = refs.beatLocation(parentBeatRef);
    if (parentLocation == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '父节点 $parentBeatRef 不是分镜引用',
        location: parentBeatRef,
      );
    }
    final target = _resolveMoveTarget(
      op: op,
      currentIndex: location.command,
      currentScene: location.scene,
      containerScene: parentLocation.scene,
      containerBeat: parentLocation.beat,
      kind: 'command',
      containerLength: nodes[parentLocation.scene].beats[parentLocation.beat].commands.length,
      beatLocation: parentLocation,
    );
    if (parentLocation.scene == location.scene &&
        parentLocation.beat == location.beat &&
        target == location.command) {
      _beginOp(ref);
      return;
    }
    final command = nodes[location.scene]
        .beats[location.beat]
        .commands
        .removeAt(location.command);
    refs.moveCommand(
      location.scene,
      location.beat,
      location.command,
      parentLocation.scene,
      parentLocation.beat,
      target,
    );
    nodes[parentLocation.scene]
        .beats[parentLocation.beat]
        .commands
        .insert(target, command);
    _beginOp(ref);
    affectedScenes.add(refs.sceneRefAt(parentLocation.scene)!);
  }

  /// 解析 move 的目标下标（已按“移除后”的列表坐标返回）。
  int _resolveMoveTarget({
    required Map<String, Object?> op,
    required int currentIndex,
    required int currentScene,
    required int? containerScene,
    required String kind,
    required int containerLength,
    int? containerBeat,
    ({int scene, int beat})? beatLocation,
  }) {
    final before = _optionalRef(op['before']);
    final after = _optionalRef(op['after']);
    final sameContainer =
        kind == 'scene' ||
        (kind == 'beat' && containerScene == currentScene) ||
        (kind == 'command' &&
            containerScene == currentScene &&
            containerBeat == beatLocation!.beat);
    final anchors = <String>[
      if (before.isNotEmpty) before,
      if (after.isNotEmpty) after,
    ];
    if (anchors.length > 1) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'before 与 after 不能同时指定',
      );
    }
    final index = op['index'];
    if (index != null && (index is! int || index < 0)) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'index 必须是非负整数',
      );
    }
    int rawIndex;
    if (before.isNotEmpty) {
      rawIndex = _indexOfAnchor(
        before,
        kind: kind,
        scene: containerScene,
        beat: containerBeat,
      );
    } else if (after.isNotEmpty) {
      rawIndex =
          _indexOfAnchor(
            after,
            kind: kind,
            scene: containerScene,
            beat: containerBeat,
          ) +
          1;
    } else if (index is int) {
      rawIndex = index;
    } else {
      rawIndex = containerLength;
    }
    if (!sameContainer) {
      final result = rawIndex;
      if (result < 0 || result > containerLength) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '目标位置越界（0–$containerLength）',
        );
      }
      return result;
    }
    // 同容器移动：锚点不能是自己；移除后目标下标需左移一位。
    final selfRef =
        kind == 'scene'
            ? refs.sceneRefAt(currentIndex)
            : kind == 'beat'
            ? refs.beatRefAt(currentScene, currentIndex)
            : refs.commandRefAt(currentScene, containerBeat!, currentIndex);
    if (ancestorsContains(anchors, selfRef)) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '不能把对象移动到自身锚点旁边',
        location: selfRef,
      );
    }
    var adjusted = rawIndex;
    if (adjusted > currentIndex) adjusted -= 1;
    final max = containerLength - 1;
    if (adjusted < 0 || adjusted > max) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '目标位置越界（0–$max）',
      );
    }
    return adjusted;
  }

  bool ancestorsContains(List<String> anchors, String? ref) =>
      ref != null && anchors.contains(ref);

  int _indexOfAnchor(
    String anchor, {
    required String kind,
    required int? scene,
    int? beat,
  }) {
    switch (kind) {
      case 'scene':
        final index = refs.sceneIndex(anchor);
        if (index == null) {
          throw EditorToolError(
            code: EditorToolError.invalidOperation,
            message: '锚点 $anchor 不是幕引用',
            location: anchor,
          );
        }
        return index;
      case 'beat':
        final location = refs.beatLocation(anchor);
        if (location == null || location.scene != scene) {
          throw EditorToolError(
            code: EditorToolError.invalidOperation,
            message: '锚点 $anchor 不在目标幕中',
            location: anchor,
          );
        }
        return location.beat;
      case 'command':
        final location = refs.commandLocation(anchor);
        if (location == null ||
            location.scene != scene ||
            location.beat != beat) {
          throw EditorToolError(
            code: EditorToolError.invalidOperation,
            message: '锚点 $anchor 不在目标分镜中',
            location: anchor,
          );
        }
        return location.command;
      default:
        throw const EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '未知锚点类型',
        );
    }
  }

  void _duplicate(Map<String, Object?> op) {
    final ref = _resolve(op['ref'], field: 'ref');
    _requireScopeRef('duplicate', ref);
    if (refs.sceneIndex(ref) != null) {
      _duplicateScene(ref, op);
      return;
    }
    final beat = refs.beatLocation(ref);
    if (beat != null) {
      _duplicateBeat(ref, beat, op);
      return;
    }
    final command = refs.commandLocation(ref);
    if (command != null) {
      _duplicateCommand(ref, command, op);
      return;
    }
    throw EditorToolError(
      code: EditorToolError.staleReference,
      message: '引用 $ref 不存在',
      location: ref,
    );
  }

  void _duplicateScene(String ref, Map<String, Object?> op) {
    final from = refs.sceneIndex(ref)!;
    final source = nodes[from];
    final insertAt = _resolveInsertIndex(
      length: nodes.length,
      op: op,
      kind: 'scene',
      allowEmpty: true,
    );
    final clone = _SceneNode(source.title, source.marker, [
      for (final beat in source.beats)
        _BeatNode(beat.title, beat.marker, [...beat.commands]),
    ]);
    final newRef = refs.addScene(insertAt);
    nodes.insert(insertAt, clone);
    final beats = <String>[];
    for (var b = 0; b < clone.beats.length; b++) {
      final beatRef = refs.addBeat(insertAt, b);
      beats.add(beatRef);
      for (var c = 0; c < clone.beats[b].commands.length; c++) {
        refs.addCommand(insertAt, b, c);
      }
    }
    _registerTemp(op, 'sceneRef', newRef);
    _beginOp(newRef);
    _lastOpRefs.addAll(beats);
    affectedScenes.add(newRef);
  }

  void _duplicateBeat(
    String ref,
    ({int scene, int beat}) location,
    Map<String, Object?> op,
  ) {
    final parentRef = _optionalRef(op['parent'] ?? op['sceneRef']);
    final targetScene = parentRef.isEmpty
        ? location.scene
        : refs.sceneIndex(parentRef);
    if (targetScene == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '父节点 $parentRef 不是幕引用',
        location: parentRef,
      );
    }
    if (targetScene != location.scene) {
      _requireScopeRef('duplicate', parentRef);
    }
    final insertAt = _resolveInsertIndex(
      length: nodes[targetScene].beats.length,
      op: op,
      kind: 'beat',
      sceneIndex: targetScene,
      allowEmpty: true,
    );
    final source = nodes[location.scene].beats[location.beat];
    final clone = _BeatNode(source.title, source.marker, [...source.commands]);
    final newRef = refs.addBeat(targetScene, insertAt);
    nodes[targetScene].beats.insert(insertAt, clone);
    final commands = <String>[];
    for (var c = 0; c < clone.commands.length; c++) {
      commands.add(refs.addCommand(targetScene, insertAt, c));
    }
    _registerTemp(op, 'beatRef', newRef);
    _beginOp(newRef);
    _lastOpRefs.addAll(commands);
    affectedScenes.add(refs.sceneRefAt(targetScene)!);
  }

  void _duplicateCommand(
    String ref,
    ({int scene, int beat, int command}) location,
    Map<String, Object?> op,
  ) {
    final parentRaw = op['parent'] ?? op['beatRef'];
    String parentBeatRef;
    if (parentRaw == null) {
      parentBeatRef = refs.beatRefAt(location.scene, location.beat)!;
    } else {
      parentBeatRef = _resolve(parentRaw, field: 'parent');
    }
    final parent = refs.beatLocation(parentBeatRef);
    if (parent == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '父节点 $parentBeatRef 不是分镜引用',
        location: parentBeatRef,
      );
    }
    if (parent.scene != location.scene || parent.beat != location.beat) {
      _requireScopeRef('duplicate', parentBeatRef);
    }
    final insertAt = _resolveInsertIndex(
      length: nodes[parent.scene].beats[parent.beat].commands.length,
      op: op,
      kind: 'command',
      sceneIndex: parent.scene,
      beatIndex: parent.beat,
      allowEmpty: true,
    );
    final source = nodes[location.scene].beats[location.beat].commands[location.command];
    final newRef = refs.addCommand(parent.scene, parent.beat, insertAt);
    nodes[parent.scene].beats[parent.beat].commands.insert(insertAt, source);
    _registerTemp(op, 'commandRef', newRef);
    _beginOp(newRef);
  }

  void _remove(Map<String, Object?> op) {
    final ref = _resolve(op['ref'], field: 'ref');
    _requireScopeRef('remove', ref);
    if (refs.sceneIndex(ref) != null) {
      if (nodes.length <= 1) {
        throw const EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '不能删除最后一幕',
        );
      }
      final index = refs.sceneIndex(ref)!;
      refs.removeScene(index);
      nodes.removeAt(index);
      removedRefs.add(ref);
      _beginOp(ref);
      return;
    }
    final beat = refs.beatLocation(ref);
    if (beat != null) {
      if (nodes[beat.scene].beats.length <= 1) {
        throw const EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '不能删除一幕中的最后一个分镜',
        );
      }
      refs.removeBeat(beat.scene, beat.beat);
      nodes[beat.scene].beats.removeAt(beat.beat);
      removedRefs.add(ref);
      _beginOp(ref);
      return;
    }
    final command = refs.commandLocation(ref);
    if (command != null) {
      refs.removeCommand(command.scene, command.beat, command.command);
      nodes[command.scene].beats[command.beat].commands.removeAt(command.command);
      removedRefs.add(ref);
      _beginOp(ref);
      return;
    }
    throw EditorToolError(
      code: EditorToolError.staleReference,
      message: '引用 $ref 不存在',
      location: ref,
    );
  }

  void _setMarker(Map<String, Object?> op) {
    final ref = _resolve(op['ref'], field: 'ref');
    _requireScopeRef('set_marker', ref);
    final markerRaw = op['marker'] ??
        (op.containsKey('color') || op.containsKey('note')
            ? {'color': op['color'] ?? '', 'note': op['note'] ?? ''}
            : null);
    for (final raw in [
      if (markerRaw is Map) markerRaw['color'],
      op['color'],
    ]) {
      if (raw is! String) continue;
      final color = raw.trim();
      if (color.isEmpty || editorMarkerColors.containsKey(color)) continue;
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message:
            '不支持的标记颜色 $color，仅支持：${editorMarkerColors.keys.join('、')}',
        location: ref,
      );
    }
    final marker = markerRaw == null
        ? const EditorMarker()
        : EditorMarker.fromJson(markerRaw);
    final sceneIndex = refs.sceneIndex(ref);
    if (sceneIndex != null) {
      nodes[sceneIndex].marker = marker;
      _beginOp(ref);
      return;
    }
    final beat = refs.beatLocation(ref);
    if (beat != null) {
      nodes[beat.scene].beats[beat.beat].marker = marker;
      _beginOp(ref);
      return;
    }
    throw EditorToolError(
      code: EditorToolError.invalidOperation,
      message: '标记只能设置在幕或分镜上',
      location: ref,
    );
  }

  // ---- 批量导入 ----

  void _importScript(Map<String, Object?> op) {
    _requireProjectScope('import_script');
    final scriptText = op['script'];
    if (scriptText is! String || scriptText.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'import_script 需要非空 script 文本',
      );
    }
    final StoryScript script;
    try {
      script = StoryScript.parse(scriptText);
    } on FormatException catch (error) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '剧本解析失败：${error.message}',
      );
    }
    if (script.commands.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '剧本没有任何有效指令',
      );
    }
    final modeName = op['splitMode'] ?? op['split'];
    final mode = modeName == 'sentence'
        ? ScriptSplitMode.sentence
        : ScriptSplitMode.paragraph;
    final imported = EditorProject.fromScript(
      _stringOr(op['title'], _stringOr(project.title, '导入')),
      script,
      splitMode: mode,
    );
    var insertAt = _resolveInsertIndex(
      length: nodes.length,
      op: op,
      kind: 'scene',
      allowEmpty: true,
    );
    final createdScenes = <String>[];
    final createdBeats = <String>[];
    for (final scene in imported.scenes) {
      final sceneRef = refs.addScene(insertAt);
      final node = _SceneNode(scene.title, scene.marker, []);
      nodes.insert(insertAt, node);
      for (var b = 0; b < scene.beats.length; b++) {
        final beat = scene.beats[b];
        final beatRef = refs.addBeat(insertAt, b);
        node.beats.add(
          _BeatNode(beat.title, beat.marker, [...beat.commands]),
        );
        for (var c = 0; c < beat.commands.length; c++) {
          refs.addCommand(insertAt, b, c);
        }
        createdBeats.add(beatRef);
      }
      createdScenes.add(sceneRef);
      _touchRef(sceneRef);
      insertAt += 1;
    }
    _registerTempList(op, 'sceneRefs', createdScenes);
    _lastOpRefs
      ..clear()
      ..addAll(createdScenes);
    affectedRefs.addAll(createdScenes..addAll(createdBeats));
  }

  void _insertDialogues(Map<String, Object?> op) {
    final beatRef = _resolve(op['beatRef'], field: 'beatRef');
    _requireScopeRef('insert_dialogues', beatRef);
    final location = refs.beatLocation(beatRef);
    if (location == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '$beatRef 不是分镜引用',
        location: beatRef,
      );
    }
    final rawLines = op['lines'] ?? op['text'];
    final lines = <({String speaker, String text})>[];
    final defaultSpeaker = op['speaker'] is String ? op['speaker'] as String : '';
    if (rawLines is String) {
      for (final line in const LineSplitter().convert(rawLines)) {
        if (line.trim().isEmpty) continue;
        lines.add((speaker: defaultSpeaker, text: line.trim()));
      }
    } else if (rawLines is List) {
      for (final item in rawLines) {
        if (item is String) {
          if (item.trim().isNotEmpty) {
            lines.add((speaker: defaultSpeaker, text: item.trim()));
          }
        } else if (item is Map) {
          final text = item['text'];
          if (text is! String || text.trim().isEmpty) continue;
          lines.add((
            speaker: item['speaker'] is String
                ? item['speaker'] as String
                : defaultSpeaker,
            text: text.trim(),
          ));
        }
      }
    }
    if (lines.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'insert_dialogues 需要至少一行文本',
      );
    }
    final mode = op['mode'] == 'beats' ? 'beats' : 'commands';
    if (mode == 'beats') {
      _insertDialogueBeats(location, lines, op);
      return;
    }
    final beat = nodes[location.scene].beats[location.beat];
    final insertAt = _resolveInsertIndex(
      length: beat.commands.length,
      op: op,
      kind: 'command',
      sceneIndex: location.scene,
      beatIndex: location.beat,
      allowEmpty: true,
    );
    final created = <String>[];
    for (final (offset, line) in lines.indexed) {
      final command = _dialogueCommand(line.speaker, line.text);
      beat.commands.insert(insertAt + offset, command);
      created.add(refs.addCommand(location.scene, location.beat, insertAt + offset));
    }
    _beginOp(created.first);
    _lastOpRefs
      ..clear()
      ..addAll(created);
    _touchRef(beatRef);
  }

  void _insertDialogueBeats(
    ({int scene, int beat}) location,
    List<({String speaker, String text})> lines,
    Map<String, Object?> op,
  ) {
    final scene = nodes[location.scene];
    final insertAt = _resolveInsertIndex(
      length: scene.beats.length,
      op: op,
      kind: 'beat',
      sceneIndex: location.scene,
      allowEmpty: true,
    );
    final createdBeats = <String>[];
    for (final (offset, line) in lines.indexed) {
      final at = insertAt + offset;
      final title = line.text.length <= 14
          ? line.text
          : '${line.text.substring(0, 14)}…';
      final beatRef = refs.addBeat(location.scene, at);
      scene.beats.insert(
        at,
        _BeatNode(title, const EditorMarker(), [
          _dialogueCommand(line.speaker, line.text),
        ]),
      );
      refs.addCommand(location.scene, at, 0);
      createdBeats.add(beatRef);
    }
    _beginOp(createdBeats.first);
    _lastOpRefs
      ..clear()
      ..addAll(createdBeats);
    affectedScenes.add(refs.sceneRefAt(location.scene)!);
  }

  EditCommand _dialogueCommand(String speaker, String text) => EditCommand(
    'dialogue',
    EditCommand.normalizeArgs({
      if (speaker.trim().isNotEmpty) 'name': speaker.trim(),
      'text': text,
    }),
  );

  // ---- 素材 ----

  void _attachAsset(Map<String, Object?> op) {
    _requireProjectScope('attach_asset');
    final name = op['name'];
    if (name is! String || name.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'attach_asset 需要 name',
      );
    }
    final asset = _resolveAssetSource(op, name.trim());
    _registerAsset(asset);
    _lastOpRefs
      ..clear()
      ..add(asset.key);
  }

  void _registerAsset(EditorAsset asset) {
    if (!assets.containsKey(asset.key)) {
      if (!stagedAssets.containsKey(asset.key)) {
        _usedBytes += asset.bytes.length;
      }
      if (_usedBytes > assetLimit) {
        throw EditorToolError(
          code: EditorToolError.quotaExceeded,
          message: assetLimitMessage(assetLimit),
          details: {'limit': assetLimit, 'totalBytes': _usedBytes},
        );
      }
    }
    assets[asset.key] = asset;
    attachedAssets[asset.key] = asset;
  }

  EditorAsset _resolveAssetSource(Map<String, Object?> op, String name) {
    final keyRaw = op['key'] ?? op['assetRef'];
    if (keyRaw is String && keyRaw.isNotEmpty) {
      final mapped = attachmentAssetKeys[keyRaw] ?? keyRaw;
      final existing =
          availableAssets[mapped] ?? assets[mapped] ?? attachedAssets[mapped];
      if (existing != null) {
        final info = EditorMediaProbe.require(existing.bytes, existing.name);
        return _createResolvedAsset(name, existing.bytes, info);
      }
      // 允许直接引用作品已有素材键（仅改用途，不改字节）。
      if (assets.containsKey(keyRaw)) return assets[keyRaw]!;
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '素材 $keyRaw 不在暂存区或作品中',
        suggestedAction: '先调用 asset_import 暂存字节，或改用 base64 提供内容',
      );
    }
    final base64Raw = op['base64'] ?? op['data'];
    if (base64Raw is! String || base64Raw.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'attach_asset 需要 base64 字节或暂存素材引用',
      );
    }
    final Uint8List bytes;
    try {
      bytes = base64Decode(base64Raw);
    } on FormatException {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'base64 数据无效',
      );
    }
    final info = EditorMediaProbe.require(bytes, name);
    return _createResolvedAsset(name, bytes, info);
  }

  EditorAsset _createResolvedAsset(
    String name,
    Uint8List bytes,
    EditorMediaInfo info,
  ) {
    final normalized = _normalizeAssetName(name, info.extension);
    try {
      return EditorAsset.create(
        normalized,
        bytes,
        width: info.width,
        height: info.height,
      );
    } on FormatException catch (error) {
      final reason = bytes.isEmpty
          ? '素材内容为空'
          : bytes.length > maxAssetBytes
          ? '素材体积 ${bytes.length} 字节超过 32 MiB 上限'
          : info.isImage && (info.width > 8192 || info.height > 8192)
          ? '图片尺寸 ${info.width}x${info.height} 超过 8192 像素上限'
          : '素材格式不受支持：${error.message}';
      throw EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: reason,
        suggestedAction:
            '仅支持 PNG/JPEG/WebP/MP3/WAV/M4A/OGG，图片宽高不超过 8192 像素且单文件不超过 32 MiB',
        details: {
          'name': normalized,
          'sizeBytes': bytes.length,
          'width': info.width,
          'height': info.height,
          'kind': info.kind,
        },
      );
    }
  }

  String _normalizeAssetName(String name, String extension) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'asset.$extension';
    if (trimmed.toLowerCase().endsWith('.$extension')) return trimmed;
    final base = trimmed.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '');
    return '${base.isEmpty ? 'asset' : base}.$extension';
  }

  void _replaceAsset(Map<String, Object?> op) {
    final oldKey = op['key'] ?? op['oldKey'];
    if (oldKey is! String || oldKey.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'replace_asset 需要原素材键 key',
      );
    }
    final typeRaw = op['type'];
    final typeName = typeRaw is String && typeRaw.isNotEmpty ? typeRaw : 'background';
    final type = _fieldTypeOf(typeName);
    if (type == null) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'replace_asset 不支持素材类型 $typeName',
      );
    }
    final oldAsset = assets[oldKey];
    if (oldAsset == null) {
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '作品中没有素材 $oldKey',
        location: oldKey,
      );
    }
    final replacementOp = <String, Object?>{
      ...op,
      'key': op['newKey'] ?? op['newAssetRef'] ?? op['assetRef'],
    };
    final newAsset = _resolveAssetSource(
      replacementOp,
      _stringOr(op['name'], oldAsset.name),
    );
    final modifySource = op['modifySource'] == true;
    final scopeRaw = op['scopeRef'] ?? op['sceneRef'] ?? op['beatRef'];
    String? scopeRef;
    if (scopeRaw is String && scopeRaw.isNotEmpty) {
      scopeRef = _resolve(scopeRaw, field: 'scopeRef');
      _requireScopeRef('replace_asset', scopeRef);
    } else if (scope != null && !scope!.wholeProject) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '限定范围会话执行 replace_asset 时必须指定 scopeRef',
      );
    }
    _registerAsset(newAsset);

    final boundScene =
        scopeRef != null && refs.sceneIndex(scopeRef) != null;
    final boundBeat =
        scopeRef != null && refs.beatLocation(scopeRef) != null;
    final scopeSceneIndex = boundScene ? refs.sceneIndex(scopeRef) : null;
    final scopeBeatLocation = boundBeat ? refs.beatLocation(scopeRef) : null;

    final affectedCommands = <String>[];
    final inheritedFrom = <String>[];
    String? firstSourceBeat;
    final tags = _tagsForType(type);

    for (final (s, scene) in nodes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        final beatRef = refs.beatRefAt(s, b);
        for (final (c, command) in beat.commands.indexed) {
          if (!tags.contains(command.tag)) continue;
          final key = _assetKeyForCommand(command.tag, type);
          if (key == null || command.value(key).trim() != oldKey) continue;
          final commandRef = refs.commandRefAt(s, b, c);
          firstSourceBeat ??= beatRef;
          final inScope =
              scopeRef == null ||
              (boundScene && s == scopeSceneIndex) ||
              (boundBeat &&
                  scopeBeatLocation != null &&
                  s == scopeBeatLocation.scene &&
                  b == scopeBeatLocation.beat);
          if (!inScope && !modifySource) {
            inheritedFrom.add(commandRef ?? '$s:$b:$c');
            continue;
          }
          if (command.raw != null) {
            throw EditorToolError(
              code: EditorToolError.invalidOperation,
              message: '指令 ${commandRef ?? ''} 以原文保存，无法替换素材键',
              suggestedAction: '先把它改为结构化指令 (replace_command)',
            );
          }
          final updated = command.withArgs({key: newAsset.key});
          beat.commands[c] = updated;
          if (commandRef != null) {
            affectedCommands.add(commandRef);
            _touchRef(commandRef);
          }
          if (boundBeat) _touchRef(scopeRef);
          if (boundScene) _touchRef(scopeRef);
        }
      }
    }
    if (affectedCommands.isEmpty) {
      warnings.add('素材 $oldKey 未被 $typeName 指令引用，只更新了素材表');
    }
    if (inheritedFrom.isNotEmpty) {
      warnings.add(
        '作用范围外的 ${inheritedFrom.length} 条引用保持不变（来自 $firstSourceBeat 的继承）；'
        '如需改来源请设置 modifySource=true',
      );
    }
    _lastOpRefs
      ..clear()
      ..add(oldKey)
      ..add(newAsset.key)
      ..addAll(affectedCommands);
    if (firstSourceBeat != null) affectedRefs.add(firstSourceBeat);
  }

  FieldType? _fieldTypeOf(String name) => switch (name) {
    'background' => FieldType.background,
    'cg' || 'image' => FieldType.cg,
    'character' => FieldType.character,
    'music' => FieldType.music,
    'sound' => FieldType.sound,
    'fx' => FieldType.fx,
    _ => null,
  };

  Set<String> _tagsForType(FieldType type) => switch (type) {
    FieldType.background => const {'background'},
    FieldType.cg => const {'image'},
    FieldType.character => const {'character', 'charslot', 'charactercutin'},
    FieldType.music => const {'playmusic'},
    FieldType.sound => const {'playsound'},
    FieldType.fx => const {'bgeffect', 'effect'},
    _ => const {},
  };

  String? _assetKeyForCommand(String tag, FieldType type) {
    if (type == FieldType.background && tag == 'background') return 'image';
    if (type == FieldType.cg && tag == 'image') return 'image';
    if (type == FieldType.character) {
      return tag == 'charactercutin' ? 'name' : 'name';
    }
    if (type == FieldType.music && tag == 'playmusic') return 'key';
    if (type == FieldType.sound && tag == 'playsound') return 'key';
    if (type == FieldType.fx) return 'name';
    return null;
  }

  void _renameAsset(Map<String, Object?> op) {
    _requireProjectScope('rename_asset');
    final key = op['key'];
    final name = op['name'];
    if (key is! String || key.isEmpty || name is! String || name.trim().isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'rename_asset 需要 key 与新 name',
      );
    }
    final asset = assets[key];
    if (asset == null) {
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '作品中没有素材 $key',
        location: key,
      );
    }
    final renamed = EditorAsset.create(
      name.trim(),
      asset.bytes,
      width: asset.width,
      height: asset.height,
    );
    if (renamed.key != asset.key) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '素材内容与键不匹配，无法重命名',
      );
    }
    assets[key] = renamed;
    _lastOpRefs
      ..clear()
      ..add(key)
      ..add(renamed.name);
  }

  // ---- 位置与临时引用 ----

  int _resolveInsertIndex({
    required int length,
    required Map<String, Object?> op,
    required String kind,
    int? sceneIndex,
    int? beatIndex,
    required bool allowEmpty,
  }) {
    final before = _optionalRef(op['before']);
    final after = _optionalRef(op['after']);
    if (before.isNotEmpty && after.isNotEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'before 与 after 不能同时指定',
      );
    }
    int index;
    if (before.isNotEmpty) {
      index = _indexOfAnchor(before, kind: kind, scene: sceneIndex, beat: beatIndex);
    } else if (after.isNotEmpty) {
      index =
          _indexOfAnchor(after, kind: kind, scene: sceneIndex, beat: beatIndex) +
          1;
    } else if (op['index'] != null) {
      final raw = op['index'];
      if (raw is! int) {
        throw const EditorToolError(
          code: EditorToolError.invalidOperation,
          message: 'index 必须是整数',
        );
      }
      index = raw;
    } else {
      index = length;
    }
    if (index < 0 || index > length) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '插入位置越界（0–$length）',
      );
    }
    return index;
  }

  void _registerTemp(Map<String, Object?> op, String defaultKey, String ref) {
    final temp = op['tempRef'];
    if (temp is String && temp.trim().isNotEmpty) {
      tempRefs[temp.trim()] = ref;
    }
    final key = op['refKey'];
    if (key is String && key.trim().isNotEmpty) {
      tempRefs[key.trim()] = ref;
    }
  }

  void _registerTempList(
    Map<String, Object?> op,
    String defaultKey,
    List<String> refsList,
  ) {
    final temp = op['tempRefs'] ?? op['tempRef'];
    if (temp is String && temp.trim().isNotEmpty) {
      tempRefs[temp.trim()] = refsList.isEmpty ? '' : refsList.first;
    }
    for (final ref in refsList) {
      tempRefs.putIfAbsent(ref, () => ref);
    }
  }

  String _stringOr(Object? value, String fallback) =>
      value is String && value.trim().isNotEmpty ? value.trim() : fallback;

  // ---- 产出 ----

  EditorPatchResult build({required bool dryRun}) {
    if (nodes.isEmpty) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '操作后作品没有任何幕',
      );
    }
    for (final (s, scene) in nodes.indexed) {
      if (scene.beats.isEmpty) {
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '第 ${s + 1} 幕「${scene.title}」没有任何分镜，禁止生成空幕',
        );
      }
    }
    final scenes = [
      for (final scene in nodes)
        EditorScene(scene.title, [
          for (final beat in scene.beats)
            StoryBeat(beat.title, List.unmodifiable(beat.commands), beat.marker),
        ], scene.marker),
    ];
    final next = project.copyWith(
      title: title,
      scenes: List.unmodifiable(scenes),
      assets: Map.unmodifiable(assets),
    );
    try {
      next.compile();
    } on FormatException catch (error) {
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '操作后作品无法编译：${error.message}',
      );
    }
    if (!refs.matches(next)) {
      // 结构对齐失败属于内部错误，直接暴露而不是带着错位引用继续。
      throw const EditorToolError(
        code: EditorToolError.staleReference,
        message: '引用表与作品结构不一致，请重新读取',
      );
    }
    final sortedAffected = affectedRefs.toList()..sort();
    final sortedScenes = affectedScenes.toList()..sort();
    return EditorPatchResult(
      project: next,
      refs: refs,
      dryRun: dryRun,
      tempRefs: Map.unmodifiable(tempRefs),
      attachedAssets: Map.unmodifiable(attachedAssets),
      warnings: List.unmodifiable(warnings),
      changes: List.unmodifiable(changes),
      affectedRefs: List.unmodifiable(sortedAffected),
      affectedScenes: List.unmodifiable(sortedScenes),
      removedRefs: List.unmodifiable(removedRefs),
    );
  }
}

/// 供查询与测试使用的指令目录校验：未知 tag 不在可播放定义中。
bool isCatalogKnownCommand(String tag) =>
    CommandCatalog.instance.command(tag) != null;

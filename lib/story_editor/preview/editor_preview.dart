import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_player/fx/fx_asset.dart';
import 'package:arknights_story_player/story_player/fx/fx_loader.dart';
import 'package:arknights_story_player/story_player/runtime/just_audio_output.dart';
import 'package:arknights_story_player/story_player/runtime/story_audio.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_thumbnail_cache.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_prts_bundle.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/timeline/editor_timeline.dart';

const _imageFields = {FieldType.background, FieldType.cg, FieldType.character};
const _audioFields = {FieldType.music, FieldType.sound};

/// 支持在编辑舞台直接单条试放完整动画的动态指令集合。
const dynamicPreviewTags = {
  'effect',
  'bgeffect',
  'backgroundtween',
  'imagetween',
  'camerashake',
  'curtain',
  'blocker',
  'cameraeffect',
  'focusout',
};

/// 判断指令是否支持在舞台悬浮栏进行单条即时试放（Micro-Play）。
bool isDynamicPreviewCommand(EditCommand command) {
  if (command.raw != null) return false;
  if (!dynamicPreviewTags.contains(command.tag)) return false;
  if (command.tag == 'camerashake' &&
      command.value('stop').trim().toLowerCase() == 'true') {
    return false;
  }
  return true;
}

/// 估算单条动态指令试放时的超时上限，避免循环特效或持续震动常驻不退。
Duration estimateMicroPlayDuration(EditCommand command) {
  double numArg(String key, double fallback) {
    final parsed = double.tryParse(command.value(key).trim());
    return parsed != null && parsed.isFinite ? parsed : fallback;
  }

  final isLoop = command.value('loop').trim().toLowerCase() == 'true';
  if (isLoop || command.tag == 'bgeffect') {
    return const Duration(seconds: 3);
  }
  final delay = numArg('delay', 0).clamp(0.0, 4.0);
  double seconds;
  switch (command.tag) {
    case 'backgroundtween':
    case 'imagetween':
    case 'focusout':
      seconds = numArg('duration', 0.8);
    case 'camerashake':
      final raw = numArg('duration', -1);
      seconds = raw < 0 ? 2.0 : raw;
    case 'curtain':
      seconds = numArg('fadetime', 0.4);
    case 'blocker':
    case 'cameraeffect':
      seconds = numArg('fadetime', 0.4);
    case 'effect':
      seconds = numArg('fadetime', 0.3) + 1.5;
    default:
      seconds = 0.8;
  }
  final ms = ((seconds.clamp(0.0, 5.5) + delay) * 1000).round() + 300;
  return Duration(milliseconds: ms.clamp(350, 6000));
}

/// 跨分镜继承的舞台对象描述（由 [resolveInheritedStageObjects] 统一推导）。
class InheritedStageObject {
  const InheritedStageObject({
    required this.slot,
    required this.value,
    required this.tag,
    required this.label,
    required this.keyName,
    required this.sourceScene,
    required this.sourceBeat,
    required this.sourceCommand,
  });

  final TrackSlot slot;
  final TrackValue value;
  final String tag;
  final String label;
  final String keyName;
  final int sourceScene;
  final int sourceBeat;
  final int sourceCommand;

  /// 是否对应舞台画布上可拖拽定位的可见对象句柄。
  bool get isStageHandle => const {
    'background',
    'image',
    'charslot',
    'subtitle',
  }.contains(tag);
}

/// 解析进入指定分镜 `(scene, beat)` 时继承自前序分镜的全部轨道对象（单一真源）。
///
/// 复用 [EditorTimeline.stateBeforeBeat] 的清场与跨幕继承语义，
/// 供 `EditorStage._handles()` 与编排台 `_timelineInheritance()` 共同消费。
List<InheritedStageObject> resolveInheritedStageObjects(
  EditorProject project,
  int scene,
  int beat,
) {
  if (scene < 0 || scene >= project.scenes.length) return const [];
  final targetScene = project.scenes[scene];
  if (beat < 0 || beat >= targetScene.beats.length) return const [];
  final state = EditorTimeline.of(project, scene).stateBeforeBeat(beat);
  if (state.isEmpty) return const [];
  final result = <InheritedStageObject>[];
  for (final entry in state.entries) {
    final slot = entry.key;
    final value = entry.value;
    final tag = switch (slot.kind) {
      TrackKind.background => 'background',
      TrackKind.cg => 'image',
      TrackKind.character => 'charslot',
      TrackKind.subtitle => 'subtitle',
      _ => value.command.tag,
    };
    final label = switch (slot.kind) {
      TrackKind.background => editorFields['background']!.$1,
      TrackKind.cg => editorFields['image']!.$1,
      TrackKind.character =>
        '立绘（${switch (slot.id) {
          'l' => '左',
          'r' => '右',
          _ => '中',
        }}）',
      TrackKind.subtitle => '舞台文字',
      _ => trackSlotLabel(slot),
    };
    final keyName = slot.kind == TrackKind.character
        ? '${slot.id}:${value.label}'
        : value.label;
    result.add(
      InheritedStageObject(
        slot: slot,
        value: value,
        tag: tag,
        label: label,
        keyName: keyName,
        sourceScene: value.source.scene,
        sourceBeat: value.source.beat,
        sourceCommand: value.source.command,
      ),
    );
  }
  return result;
}

/// 分支节点的单个选项定义。
class StageDecisionOption {
  const StageDecisionOption({
    required this.label,
    required this.value,
    this.disabled = false,
  });

  final String label;
  final String value;
  final bool disabled;
}

/// 当前分镜之前（含当前分镜前置）的 `decision` 分支节点。
class StageDecisionNode {
  const StageDecisionNode({
    required this.commandIndex,
    required this.sceneIndex,
    required this.beatIndex,
    required this.localIndex,
    required this.prompt,
    required this.options,
  });

  /// 在 `compiled.script.commands` 中的全局索引（直接作为 `choiceOverrides` 的键）。
  final int commandIndex;
  final int sceneIndex;
  final int beatIndex;
  final int localIndex;

  /// 该分支之前最近一句对白摘要（无则为空），帮助创作者辨认路线语境。
  final String prompt;
  final List<StageDecisionOption> options;
}

List<StageDecisionOption> _parseDecisionOptions(StoryCommand command) {
  final rawOptions = command.value('options');
  if (rawOptions.isEmpty) return const [];
  final options = rawOptions.split(';');
  final values = command.value('values').split(';');
  return [
    for (var i = 0; i < options.length; i++)
      StageDecisionOption(
        label: (options[i].startsWith('&')
                ? options[i].substring(1)
                : options[i])
            .trim(),
        value: i < values.length && values[i].trim().isNotEmpty
            ? values[i].trim()
            : '0',
        disabled: options[i].startsWith('&'),
      ),
  ];
}

/// 扫描当前分镜及之前全部 `decision` 节点，供舞台分支路线选择器展示。
List<StageDecisionNode> scanPrecedingDecisions(
  EditorProject project,
  CompiledProject compiled,
  int scene,
  int beat,
) {
  final range = compiled.ranges[(scene, beat)];
  if (range == null) return const [];
  final commands = compiled.script.commands;
  final endExclusive = range.$2.clamp(0, commands.length);
  final nodes = <StageDecisionNode>[];
  var lastPrompt = '';
  for (var i = 0; i < endExclusive; i++) {
    final c = commands[i];
    if ((c.tag == 'dialogue' || c.tag == 'dialog' || c.tag == 'aside') &&
        c.text.trim().isNotEmpty) {
      final flat = c.text.replaceAll(r'\n', ' ').replaceAll('\n', ' ').trim();
      lastPrompt = flat.length > 16 ? '${flat.substring(0, 16)}…' : flat;
      continue;
    }
    if (c.tag != 'decision') continue;
    final options = _parseDecisionOptions(c);
    if (options.isEmpty) continue;
    final loc = locateCommand(compiled, i);
    if (loc == null) continue;
    nodes.add(
      StageDecisionNode(
        commandIndex: i,
        sceneIndex: loc.sceneIndex,
        beatIndex: loc.beatIndex,
        localIndex: loc.commandIndex,
        prompt: lastPrompt,
        options: options,
      ),
    );
  }
  return nodes;
}

/// 按给定 [choiceOverrides] 模拟分支门控，返回当前分镜中被 `predicate` 跳过的本地指令索引集合。
Set<int> computeSkippedBeatCommands(
  CompiledProject compiled,
  int scene,
  int beat,
  Map<int, String> choiceOverrides,
) {
  final range = compiled.ranges[(scene, beat)];
  if (range == null) return const {};
  final (start, stop) = range;
  final commands = compiled.script.commands;
  final limit = stop.clamp(0, commands.length);
  if (limit <= 0 || start >= limit) return const {};

  var selectedValue = 0;
  Set<int>? predicates;
  bool predicateActive() =>
      selectedValue == 0 ||
      predicates == null ||
      predicates.isEmpty ||
      predicates.contains(selectedValue);

  final skipped = <int>{};
  final maxSteps = commands.length * 8;
  var cursor = 0;
  var steps = 0;
  while (cursor < limit && ++steps <= maxSteps) {
    final index = cursor++;
    final command = commands[index];
    if (command.tag != 'predicate' && !predicateActive()) {
      if (index >= start && index < stop) {
        skipped.add(index - start);
      }
      continue;
    }
    switch (command.tag) {
      case 'decision':
        final options = _parseDecisionOptions(command);
        if (options.isEmpty) {
          selectedValue = 0;
          predicates = null;
          break;
        }
        final preferred = choiceOverrides[index];
        StageDecisionOption? chosen;
        if (preferred != null && preferred.isNotEmpty) {
          for (final opt in options) {
            if (!opt.disabled && opt.value == preferred) {
              chosen = opt;
              break;
            }
          }
        }
        chosen ??= options.firstWhere(
          (opt) => !opt.disabled,
          orElse: () => const StageDecisionOption(label: '', value: '', disabled: true),
        );
        if (chosen.disabled) return skipped;
        selectedValue = int.tryParse(chosen.value) ?? 0;
        predicates = null;
      case 'predicate':
        final raw = command.value('references');
        predicates = raw.isEmpty
            ? <int>{}
            : raw.split(';').map((s) => int.tryParse(s.trim()) ?? 0).toSet();
      case 'warp':
        final target = commands.indexWhere(
          (x) => x.tag == 'label' && x.value('name') == command.value('name'),
        );
        if (target >= 0 && target < limit) {
          cursor = target + 1;
        }
    }
  }
  return skipped;
}

bool isMediaField(FieldType type) =>
    _imageFields.contains(type) ||
    _audioFields.contains(type) ||
    type == FieldType.fx;

bool needsPrts(StoryCommand c) {
  final fields = editorFields[c.tag]?.$2;
  if (fields == null) {
    return const {'character', 'interlude', 'charactercutin'}.contains(c.tag);
  }
  return fields.any((f) {
    final key = c.value(f.key);
    if (key.isEmpty || key.startsWith('local_')) return false;
    return f.type == FieldType.character ||
        key.startsWith(r'$') ||
        (_imageFields.contains(f.type) && !key.startsWith('local_'));
  });
}

/// 为正式播放器准备创作作品：复用 [EditorCatalog] 与本地/内嵌素材字节，
/// 远端依赖仍交由 [store] 预加载。调用方须在播放结束后调用返回的
/// `audioFiles.dispose()` 释放临时音频文件。
Future<({PreparedStory story, EditorAudioFiles audioFiles})>
prepareEditorPlayback(
  EditorProject project,
  AssetStore store, {
  Future<MediaCatalog> Function()? loadCatalog,
}) async {
  final compiled = project.compile();
  final document = StoryDocument(
    title: project.title,
    script: compiled.script,
    sourceHash: project.id,
  );
  final warnings = <String>[];
  MediaCatalog? base;
  if (compiled.script.commands.any(needsPrts)) {
    try {
      base = await (loadCatalog?.call() ?? MediaCatalog.load(store));
    } catch (_) {
      warnings.add('PRTS 素材目录暂不可用，请检查资源目录后重试');
    }
  }
  final catalog = EditorCatalog(
    base,
    project.assets,
    embedded: project.prtsAssets,
  );
  final localBytes = <Uri, Uint8List>{
    for (final entry in project.prtsAssets.entries)
      if (entry.value.bytes != null) entry.key: entry.value.bytes!,
    for (final asset in project.assets.values) asset.uri: asset.bytes,
  };
  final remoteAssets = <Uri>{};
  catalog.collect(
    compiled.script,
    warnings,
    onReference: (_, ref) {
      if (ref.kind == AssetKind.video) return;
      for (final file in ref.files) {
        if (!localBytes.containsKey(file.uri)) {
          remoteAssets.add(file.uri);
        }
      }
    },
  );
  if (remoteAssets.isNotEmpty) {
    warnings.addAll(await store.preload(remoteAssets));
  }
  final audioFiles = EditorAudioFiles();
  Future<Uri> resolveAudio(Uri uri) async {
    final bytes = localBytes[uri];
    if (bytes != null) {
      return audioFiles.resolve(uri, () async => bytes);
    }
    await store.load(uri);
    return store.playableUri(uri);
  }

  return (
    story: PreparedStory(
      document,
      catalog,
      store,
      warnings,
      localBytes: localBytes,
      audioResolver: resolveAudio,
    ),
    audioFiles: audioFiles,
  );
}

class EditorCatalog extends MediaCatalog {
  EditorCatalog(MediaCatalog? prts, this.local, {this.embedded = const {}})
    : super(
        variables: prts?.variables ?? const {},
        characters: prts?.characters ?? const {},
        backgroundPpu: prts?.backgroundPpu ?? const {},
        assetBase: prts?.assetBase,
      );

  final Map<String, EditorAsset> local;
  final Map<Uri, PrtsAsset> embedded;
  late final _offlineAudio = {
    for (final asset in embedded.values)
      if (asset.kind == 'audio' && asset.bytes != null)
        for (final key in {asset.sourceKey, ...asset.audioKeys})
          key.trim().toLowerCase(): asset.uri,
  };
  late final _offlineCharacters = {
    for (final asset in embedded.values)
      if (asset.kind == 'image' && asset.bytes != null)
        for (final entry in asset.characterArt.entries)
          entry.key: (asset.uri, entry.value),
  };

  @override
  Uri image(String key, {bool cg = false, String kind = ''}) =>
      local[key]?.uri ?? super.image(key, cg: cg, kind: kind);

  @override
  String? characterBase(String key) =>
      local[key]?.isImage == true ? key : super.characterBase(key);
  @override
  Uri? audio(String key) =>
      local[key]?.uri ??
      super.audio(key) ??
      _offlineAudio[key.trim().toLowerCase()];

  @override
  CharacterArt? character(String key) {
    final asset = local[key];
    if (asset == null) {
      final resolved = super.character(key);
      if (resolved != null) return resolved;
      final saved = _offlineCharacters[key.trim().toLowerCase()];
      if (saved == null) return null;
      final (uri, art) = saved;
      final g = art.geometry;
      return CharacterArt(
        body: uri,
        size: ui.Size(g[0], g[1]),
        position: ui.Offset(g[2], g[3]),
        face: art.face,
        faceRect: art.face == null
            ? null
            : ui.Rect.fromLTWH(g[4], g[5], g[6], g[7]),
      );
    }
    if (!asset.isImage) return null;
    final scale = (720 / asset.height).clamp(0.0, 1.0);
    final size = ui.Size(asset.width * scale, asset.height * scale);
    return CharacterArt(
      body: asset.uri,
      size: size,
      position: ui.Offset(0, -size.height / 2),
    );
  }
}

/// 试播阶段的单条警告，附带产生警告的脚本指令全局索引（-1 表示无法定位）。
class StageWarning {
  const StageWarning(this.message, {this.commandIndex = -1});

  final String message;
  final int commandIndex;
}

/// 把脚本指令的全局索引定位为（幕, 分镜, 指令）坐标；越界返回 null。
({int sceneIndex, int beatIndex, int commandIndex})? locateCommand(
  CompiledProject compiled,
  int index,
) {
  if (index < 0) return null;
  for (final entry in compiled.ranges.entries) {
    final (start, stop) = entry.value;
    if (index >= start && index < stop) {
      return (
        sceneIndex: entry.key.$1,
        beatIndex: entry.key.$2,
        commandIndex: index - start,
      );
    }
  }
  return null;
}

/// 把校验问题与试播警告合并成可跳转的问题列表，只有能定位的警告才带坐标。
List<EditorIssue> previewIssues({
  required CompiledProject compiled,
  required List<EditorIssue> validated,
  required List<StageWarning> warnings,
  required Iterable<String> liveWarnings,
}) {
  final located = <String, EditorIssue>{
    for (final issue in validated) issue.message: issue,
  };
  for (final warning in warnings) {
    final place = locateCommand(compiled, warning.commandIndex);
    if (place == null) continue;
    located.putIfAbsent(
      warning.message,
      () => EditorIssue(
        warning.message,
        sceneIndex: place.sceneIndex,
        beatIndex: place.beatIndex,
        commandIndex: place.commandIndex,
      ),
    );
  }
  final messages = <String>{
    for (final issue in validated) issue.message,
    for (final warning in warnings) warning.message,
    ...liveWarnings,
  };
  return [
    for (final message in messages) located[message] ?? EditorIssue(message),
  ];
}

class PreparedStage {
  PreparedStage(
    this.engine,
    this.catalog,
    this.textures,
    this.audio,
    this.audioFiles, {
    this.warnings = const [],
  });
  final StoryEngine engine;
  final EditorCatalog catalog;
  final Map<Uri, ui.Image> textures;
  final StoryAudio? audio;
  final EditorAudioFiles? audioFiles;
  final List<StageWarning> warnings;

  void dispose() {
    engine.dispose();
    final files = audioFiles;
    if (files != null) unawaited(files.dispose());
  }
}

/// 当前创作页独占；只读借用已有 PRTS 缓存，缺失资源临时读取。
class EditorPreviewResources extends ChangeNotifier {
  EditorPreviewResources(
    this.store, {
    AssetBundle? bundle,
    Future<EditorMaterialIndex>? materialIndex,
  }) : _bundle = bundle ?? rootBundle,
       _materialIndexOverride = materialIndex,
       _thumbnails = EditorThumbnailCache(store);

  static const bundledMediaCatalogAsset = 'assets/editor/media_catalog.json';

  final AssetStore store;
  final AssetBundle _bundle;
  final Future<EditorMaterialIndex>? _materialIndexOverride;
  final EditorThumbnailCache _thumbnails;
  late final Future<EditorMaterialIndex> materialIndex =
      _materialIndexOverride ??
      EditorMaterialRepository(bundle: _bundle).load();
  final _textures = <(Uri, String?), Future<ui.Image>>{};
  final _assets = <String, Future<FxAsset>>{};
  static final _defaultCatalog = MediaCatalog(
    variables: const {},
    characters: const {},
    backgroundPpu: const {},
  );
  Future<MediaCatalog>? _catalog;
  Future<MediaCatalog?>? _bundledCatalogFuture;
  MediaCatalog? _bundledCatalog;
  MediaCatalog? _onlineCatalog;
  MediaCatalog? _mergedPickerCatalog;
  Future<MediaCatalog>? _pendingPickerRefresh;
  Future<List<String>>? _effects;
  List<String>? _onlineCgImages;
  Future<List<String>>? _pendingCgImages;
  bool _cgOffline = false;
  bool _closed = false;
  Listenable get mediaAvailability => this;
  bool get cgOffline => _cgOffline;
  @visibleForTesting
  int get cachedThumbnailBodyCount => _thumbnails.cachedBodyCount;
  final _missingTextures = <Uri>{};
  final _missingEffects = <String>{};
  final _missingAudio = <Uri>{};
  MediaCatalog? _resolvedPrts;

  bool mediaUnavailable(FieldType type, String key) {
    final catalog = _resolvedPrts ?? _defaultCatalog;
    switch (type) {
      case FieldType.background:
      case FieldType.cg:
        final uri = catalog.image(key, cg: type == FieldType.cg);
        return _missingTextures.contains(uri);
      case FieldType.character:
        final uri = catalog.character(key)?.body;
        return uri == null
            ? _resolvedPrts != null
            : _missingTextures.contains(uri);
      case FieldType.music:
      case FieldType.sound:
        final uri = catalog.audio(key);
        return uri == null
            ? !key.startsWith(r'$') || _resolvedPrts != null
            : _missingAudio.contains(uri);
      case FieldType.fx:
        return _missingEffects.contains(key);
      default:
        return false;
    }
  }

  CharacterArt? _resolveCharacterSync(String raw) {
    final merged = _mergedPickerCatalog;
    if (merged != null) return merged.character(raw);
    final live = _onlineCatalog ?? _resolvedPrts;
    if (live != null) {
      final art = live.character(raw);
      if (art != null) return art;
    }
    return _bundledCatalog?.character(raw);
  }

  Future<CharacterArt?> _resolveCharacterForThumbnail(String raw) async {
    final merged = _mergedPickerCatalog;
    if (merged != null) return merged.character(raw);
    final live = _onlineCatalog ?? _resolvedPrts;
    if (live != null) {
      final art = live.character(raw);
      if (art != null) return art;
    }
    final bundled = _bundledCatalog ?? await _loadBundledCatalog();
    final bundledArt = bundled?.character(raw);
    if (bundledArt != null) return bundledArt;
    try {
      final catalog = await prts();
      return catalog.character(raw);
    } catch (_) {
      return null;
    }
  }

  /// 同步命中编排台/选择器缩略图缓存；未命中返回 null，由调用方按需异步加载。
  ImageProvider? peekThumbnail(
    String key, {
    bool cg = false,
    bool isCharacter = false,
  }) => _thumbnails.peek(
    key,
    cg: cg,
    isCharacter: isCharacter,
    resolveCharacterSync: _resolveCharacterSync,
  );

  /// 加载并解码降采样后的缩略图 Provider，同键值在当前会话内去重并限制缓存上限。
  ///
  /// 立绘缩略图优先使用当前实时或随包离线目录解析（不依赖网络先加载目录），
  /// 对 `face_overlay` 差分复用短生命周期 `body` 池并在离屏合成 240px PNG 缩略图。
  Future<ImageProvider?> loadThumbnail(
    String key, {
    bool cg = false,
    bool isCharacter = false,
    String? story,
    bool refresh = false,
  }) => _thumbnails.load(
    key,
    cg: cg,
    isCharacter: isCharacter,
    story: story,
    refresh: refresh,
    resolveScene: (raw, {required bool cg}) =>
        _defaultCatalog.image(raw, cg: cg),
    resolveCharacter: _resolveCharacterForThumbnail,
  );

  /// 释放立绘缩略图合成期间复用的短生命周期 `body` 图像池（切换角色或关闭选择器时调用）。
  void releaseThumbnailBodies() => _thumbnails.releaseBodies();

  Future<MediaCatalog> prts() async {
    final pending = _catalog ??= MediaCatalog.load(store, transient: true);
    try {
      final catalog = await pending;
      _onlineCatalog = catalog;
      return catalog;
    } catch (_) {
      if (identical(_catalog, pending)) _catalog = null;
      rethrow;
    }
  }

  Future<MediaCatalog?> _loadBundledCatalog() {
    return _bundledCatalogFuture ??= () async {
      try {
        final raw = await _bundle.loadString(
          bundledMediaCatalogAsset,
          cache: false,
        );
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) return null;
        final characters = decoded['characters'];
        final variables = decoded['variables'];
        final backgroundPpu = decoded['backgroundPpu'];
        if (characters is! Map || variables is! Map || backgroundPpu is! Map) {
          return null;
        }
        final variableMap = Map<String, dynamic>.from(variables);
        if (!variableMap.keys.any((k) => k.toLowerCase() == 'e_snakeslayer')) {
          variableMap['e_snakeslayer'] = 'avg_079_daoguang01';
        }
        final catalog = MediaCatalog(
          variables: variableMap,
          characters: Map<String, dynamic>.from(characters),
          backgroundPpu: Map<String, dynamic>.from(backgroundPpu),
        );
        _bundledCatalog = catalog;
        return catalog;
      } catch (_) {
        return null;
      }
    }();
  }

  static Map<String, dynamic> _mergeCatalogTable(
    Map<String, dynamic> base,
    Map<String, dynamic> override,
  ) {
    if (base.isEmpty) return Map<String, dynamic>.of(override);
    if (override.isEmpty) return Map<String, dynamic>.of(base);
    final merged = Map<String, dynamic>.of(base);
    final lowerToKey = <String, String>{
      for (final key in merged.keys) key.toLowerCase(): key,
    };
    for (final entry in override.entries) {
      final existing = lowerToKey[entry.key.toLowerCase()];
      if (existing != null && existing != entry.key) {
        merged.remove(existing);
      }
      merged[entry.key] = entry.value;
      lowerToKey[entry.key.toLowerCase()] = entry.key;
    }
    return merged;
  }

  static MediaCatalog _mergeCatalogs(
    MediaCatalog bundled,
    MediaCatalog online,
  ) {
    final variables = _mergeCatalogTable(bundled.variables, online.variables);
    if (!variables.keys.any((k) => k.toLowerCase() == 'e_snakeslayer')) {
      variables['e_snakeslayer'] = 'avg_079_daoguang01';
    }
    return MediaCatalog(
      variables: variables,
      characters: _mergeCatalogTable(bundled.characters, online.characters),
      backgroundPpu: _mergeCatalogTable(
        bundled.backgroundPpu,
        online.backgroundPpu,
      ),
      assetBase: online.assetBase,
    );
  }

  /// 选择器目录：优先读取随包离线目录，无包内目录时回退到 [prts]。
  Future<MediaCatalog> pickerCatalog() async {
    final merged = _mergedPickerCatalog;
    if (merged != null) return merged;
    final bundled = await _loadBundledCatalog();
    if (bundled != null) {
      final online = _onlineCatalog ?? _resolvedPrts;
      if (online != null) {
        return _mergedPickerCatalog ??= _mergeCatalogs(bundled, online);
      }
      return bundled;
    }
    return prts();
  }

  /// 拉取在线 PRTS 目录并与包内目录合并（在线优先）；失败时回退到包内目录。
  Future<MediaCatalog> refreshPickerCatalog() async {
    final merged = _mergedPickerCatalog;
    if (merged != null) return merged;
    final pending = _pendingPickerRefresh ??= _refreshPickerCatalog();
    try {
      return await pending;
    } finally {
      if (identical(_pendingPickerRefresh, pending)) {
        _pendingPickerRefresh = null;
      }
    }
  }

  Future<MediaCatalog> _refreshPickerCatalog() async {
    final bundled = await _loadBundledCatalog();
    try {
      final online = await prts();
      final merged = bundled == null ? online : _mergeCatalogs(bundled, online);
      _mergedPickerCatalog = merged;
      return merged;
    } catch (_) {
      if (bundled != null) return bundled;
      rethrow;
    }
  }

  Future<Uint8List> loadBytes(Uri uri) => store.loadTransient(uri);

  Future<List<String>> cgImages() async {
    final cached = _onlineCgImages;
    if (cached != null) return cached;
    final pending = _pendingCgImages ??= _loadMergedCgImages();
    try {
      return await pending;
    } finally {
      if (identical(_pendingCgImages, pending)) _pendingCgImages = null;
    }
  }

  Future<Set<String>> _staticCgKeys() async {
    try {
      final index = await materialIndex;
      return {
        for (final key in index.data.cgs.keys)
          if (key.trim().isNotEmpty) key.trim().toLowerCase(),
      };
    } catch (_) {
      return const <String>{};
    }
  }

  Future<List<String>> _loadMergedCgImages() async {
    final staticFuture = _staticCgKeys();
    try {
      final online = await _loadCgImages();
      final staticKeys = await staticFuture;
      final merged = <String>{...staticKeys, ...online}.toList()..sort();
      _cgOffline = false;
      _onlineCgImages = merged;
      return merged;
    } catch (_) {
      final staticKeys = await staticFuture;
      if (staticKeys.isNotEmpty) {
        _cgOffline = true;
        return staticKeys.toList()..sort();
      }
      _cgOffline = false;
      rethrow;
    }
  }

  Future<List<String>> _loadCgImages() async {
    final endpoint = Uri.https(
      'torappu.prts.wiki',
      '/api/v1/story-resources/explore',
    );
    const pageSize = 500;
    Future<Map<String, dynamic>> loadPage(int page) async {
      final uri = endpoint.replace(
        queryParameters: {
          'type': 'image',
          'page': '$page',
          'pageSize': '$pageSize',
        },
      );
      return jsonDecode(utf8.decode(await store.loadTransient(uri)))
          as Map<String, dynamic>;
    }

    final first = await loadPage(1);
    final pageCount = first['pageCount'];
    if (pageCount is! int || pageCount < 1 || pageCount > 100) {
      throw const FormatException('PRTS CG 索引页数无效');
    }
    final keys = <String>{};
    void addKeys(Map<String, dynamic> data) {
      final entries = data['entries'];
      if (entries is! List) throw const FormatException('PRTS CG 索引格式无效');
      for (final entry in entries) {
        if (entry is! Map || entry['resource'] is! Map) continue;
        final resource = entry['resource'] as Map;
        final key = resource['id'];
        if (resource['type'] == 'image' &&
            key is String &&
            RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(key)) {
          keys.add(key.toLowerCase());
        }
      }
    }

    addKeys(first);
    for (var page = 2; page <= pageCount; page++) {
      addKeys(await loadPage(page));
    }
    return keys.toList()..sort();
  }

  Future<List<String>> effects() => _effects ??= () async {
    final manifest = await AssetManifest.loadFromAssetBundle(_bundle);
    final names = {
      for (final path in manifest.listAssets())
        if (path.startsWith('assets/fx-runtime/') && path.endsWith('/fx.json'))
          path.split('/')[3],
    }.toList()..sort();
    return names;
  }();

  Future<ui.Image> _texture(
    Uri uri,
    Future<Uint8List> Function() load, {
    String? digest,
  }) async {
    if (_closed) throw StateError('预览已关闭');
    final key = (uri, digest);
    final pending = _textures.putIfAbsent(key, () async {
      final codec = await ui.instantiateImageCodec(await load());
      try {
        final image = (await codec.getNextFrame()).image;
        if (_closed) {
          image.dispose();
          throw StateError('预览已关闭');
        }
        return image;
      } finally {
        codec.dispose();
      }
    });
    try {
      return await pending;
    } catch (_) {
      if (identical(_textures[key], pending)) _textures.remove(key);
      rethrow;
    }
  }

  /// 仅清点编译后的实际引用；不使用导入清单中的 URL 发起下载。
  Future<({List<PrtsAsset> assets, int videos, List<String> warnings})>
  collectPrtsDependencies(EditorProject project) async {
    final script = project.compile().script;
    final warnings = <String>[];
    final local = {for (final asset in project.assets.values) asset.uri};
    final assets = <Uri, PrtsAsset>{};
    final videos = <Uri>{};
    MediaCatalog? base;
    if (script.commands.any(needsPrts)) {
      try {
        base = await prts();
      } catch (_) {
        warnings.add('PRTS 素材目录不可用，无法清点依赖目录解析的引用。');
      }
    }
    final catalog = EditorCatalog(
      base,
      project.assets,
      embedded: project.prtsAssets,
    );
    catalog.collect(
      script,
      warnings,
      onReference: (_, ref) {
        final audio = ref.kind == AssetKind.music || ref.kind == AssetKind.sfx;
        for (final file in ref.files) {
          final uri = file.uri;
          if (ref.kind == AssetKind.video) {
            videos.add(uri);
          } else if (!local.contains(uri) && PrtsAsset.isPrtsUri(uri)) {
            var asset =
                assets[uri] ??
                PrtsAsset(
                  uri: uri,
                  kind: audio ? 'audio' : 'image',
                  sourceKey: file.sourceKey,
                );
            if (audio && file.sourceKey != asset.sourceKey) {
              asset = asset.withReference(audioKey: file.sourceKey);
            }
            if (ref.kind == AssetKind.character) {
              final art = catalog.character(file.sourceKey);
              final face = art?.face;
              final rect = art?.faceRect;
              if (art != null &&
                  art.body == uri &&
                  (face == null ||
                      (rect != null && PrtsAsset.isPrtsUri(face)))) {
                asset = asset.withReference(
                  characterKey: file.sourceKey.trim().toLowerCase(),
                  art: PrtsCharacterArt([
                    art.size.width,
                    art.size.height,
                    art.position.dx,
                    art.position.dy,
                    if (rect != null) ...[
                      rect.left,
                      rect.top,
                      rect.width,
                      rect.height,
                    ],
                  ], face: face),
                );
              }
            }
            assets[uri] = asset;
          } else if (!local.contains(uri)) {
            warnings.add('非 PRTS 目录资源不打包：${file.sourceKey}');
          }
        }
      },
    );
    return (
      assets: assets.values.toList(),
      videos: videos.length,
      warnings: warnings,
    );
  }

  Future<PreparedStage> prepare(
    EditorProject project,
    CompiledProject compiled, {
    required int end,
    required bool audible,
    required bool Function() active,
    PlaybackSettings settings = const PlaybackSettings(),
    void Function(int completed, int total)? onProgress,
  }) async {
    final script = StoryScript(
      compiled.script.commands.take(end).toList(growable: false),
    );
    final warnings = <String>[];
    final locations = {
      for (final (i, c) in script.commands.indexed)
        c.line: compiled.locations[i],
    };
    String locate(String text) => text.replaceFirstMapped(
      RegExp(r'^第 (\d+) 行'),
      (m) => locations[int.parse(m[1]!)] ?? m[0]!,
    );
    final indexByLine = {
      for (final (i, c) in script.commands.indexed) c.line: i,
    };
    final warningIndexes = <String, int>{};
    void warn(String text, [int index = -1]) {
      warnings.add(text);
      warningIndexes.putIfAbsent(text, () => index);
    }

    MediaCatalog? base;
    if (script.commands.any(needsPrts)) {
      try {
        base = await prts();
      } catch (e) {
        warn('PRTS 素材目录暂不可用，请检查资源目录后重试');
      }
    }
    if (!active() || _closed) throw StateError('预览已关闭');
    final catalog = EditorCatalog(
      base,
      project.assets,
      embedded: project.prtsAssets,
    );
    if (base != null && !identical(_resolvedPrts, base)) {
      _resolvedPrts = base;
      notifyListeners();
    }
    final local = {for (final a in project.assets.values) a.uri: a};
    Future<Uint8List> bytes(Uri u) async =>
        local[u]?.bytes ??
        project.prtsAssets[u]?.bytes ??
        await store.loadTransient(u, story: project.derivedFrom);
    final textures = <Uri, ui.Image>{};
    final imageRefs = <Uri, Set<String>>{};
    final imageIndexes = <Uri, int>{};
    catalog.collect(
      script,
      warnings,
      onReference: (line, ref) {
        if (const {
          AssetKind.music,
          AssetKind.sfx,
          AssetKind.video,
        }.contains(ref.kind)) {
          return;
        }
        for (final file in ref.files) {
          (imageRefs[file.uri] ??= {}).add(locations[line] ?? '第 $line 行');
          imageIndexes.putIfAbsent(file.uri, () => indexByLine[line] ?? -1);
        }
      },
    );
    final entries = imageRefs.entries.toList();
    final effectCommands = script.commands
        .where(
          (c) =>
              (c.tag == 'bgeffect' || c.tag == 'effect') &&
              c.value('name').isNotEmpty,
        )
        .toList();
    final totalSteps = entries.length + effectCommands.length;
    var completedSteps = 0;
    onProgress?.call(0, totalSteps);
    for (var i = 0; i < entries.length && active() && !_closed; i += 6) {
      await Future.wait(
        entries.skip(i).take(6).map((entry) async {
          try {
            textures[entry.key] = await _texture(
              entry.key,
              () => bytes(entry.key),
              digest: project.prtsAssets[entry.key]?.sha256,
            );
          } catch (_) {
            if (!_closed && _missingTextures.add(entry.key)) {
              notifyListeners();
            }
            warn(
              '${entry.value.join('、')}：无法加载图片 ${entry.key.pathSegments.last}',
              imageIndexes[entry.key] ?? -1,
            );
          } finally {
            completedSteps++;
            onProgress?.call(completedSteps, totalSteps);
          }
        }),
      );
    }
    final effects = <String, FxAsset>{};
    for (final c in effectCommands) {
      if (!active() || _closed) break;
      final key = c.value('name');
      try {
        final name = resolveFxName(key, catalog.variables);
        if (effects.containsKey(name)) {
          completedSteps++;
          onProgress?.call(completedSteps, totalSteps);
          continue;
        }
        final loader = FxLoader(storyFxRoot, store, transient: true);
        final asset = await _assets.putIfAbsent(name, () => loader.load(name));
        for (final file in asset.textures) {
          final u = asset.textureUri(file);
          textures[u] = await _texture(u, () => loader.bytes(u));
        }
        effects[name] = asset;
      } catch (_) {
        if (!_closed && _missingEffects.add(key)) {
          notifyListeners();
        }
        warn('${locations[c.line]}：无法加载特效 $key', indexByLine[c.line] ?? -1);
      } finally {
        completedSteps++;
        onProgress?.call(completedSteps, totalSteps);
      }
    }
    if (!active() || _closed) throw StateError('预览已关闭');
    final audioFiles = audible ? EditorAudioFiles() : null;
    late final StoryEngine engine;
    final audio = audioFiles == null
        ? null
        : JustAudioOutput(
            catalog,
            store,
            masterVolume: settings.master,
            bgmVolume: settings.bgm,
            sfxVolume: settings.sfx,
            resolveSource: (u) => audioFiles.resolve(u, () async {
              try {
                return await bytes(u);
              } catch (_) {
                if (!_closed && _missingAudio.add(u)) {
                  notifyListeners();
                }
                rethrow;
              }
            }),
            onWarning: (message) {
              if (active()) engine.warn(message);
            },
          );
    engine = StoryEngine(
      script,
      audio: audio,
      variables: catalog.variables,
      effectAssets: effects,
      typingInterval: Duration(milliseconds: settings.typingMs.round()),
      autoWaitSeconds: settings.autoDelay,
      doctorName: settings.effectiveDoctorName,
      characterArtSize: (key) {
        final art = catalog.character(key);
        return art == null ? null : ui.Offset(art.size.width, art.size.height);
      },
      imageNaturalWidth: (key) =>
          textures[catalog.image(key, cg: true)]?.width.toDouble(),
    );
    for (final c in script.commands) {
      if (!engine.handlers.containsKey(c.tag) &&
          !const {
            'dialogue',
            'dialog',
            'aside',
            'endtip',
            'multiline',
          }.contains(c.tag)) {
        warn(
          '${locations[c.line]}：当前播放器不支持 ${c.tag}，原样保留',
          indexByLine[c.line] ?? -1,
        );
      }
    }
    engine.warnings.addAll(warnings.map(locate));
    final warningEntries = [
      for (final message in warnings)
        StageWarning(
          locate(message),
          commandIndex: warningIndexes[message] ?? -1,
        ),
    ];
    return PreparedStage(
      engine,
      catalog,
      textures,
      audio,
      audioFiles,
      warnings: warningEntries,
    );
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
    _thumbnails.dispose();
    for (final pending in _textures.values) {
      unawaited(
        pending.then(
          (image) => image.dispose(),
          onError: (Object _, StackTrace _) {},
        ),
      );
    }
  }
}

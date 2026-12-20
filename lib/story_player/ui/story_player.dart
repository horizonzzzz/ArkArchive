import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/collections/quote_editor_dialog.dart';
import 'package:arknights_story_player/app/collections/quote_share_dialog.dart';
import 'package:arknights_story_player/app/collections/quote_share_renderer.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';

import '../data/asset_store.dart';
import '../data/media_catalog.dart';
import '../data/playback_progress.dart';
import '../data/story_repository.dart';
import '../data/playback_settings.dart';
import '../runtime/just_audio_output.dart';
import '../runtime/story_audio.dart';
import '../runtime/story_engine.dart';
import '../runtime/story_video.dart';
import '../runtime/video_player_output.dart';
import '../runtime/playback_checkpoint.dart';
import '../stage_state.dart';
import '../fx/fx_asset.dart';
import '../fx/fx_loader.dart';
import '../reader/script_reader_document.dart';
import '../reader/script_reader_view.dart';
import 'story_stage.dart';
import 'stage_painter.dart';
import 'story_text.dart';

/// 可直接由关卡选择页打开；生命周期和资源不依赖应用入口。
class StoryPlayer extends StatefulWidget {
  const StoryPlayer({
    super.key,
    required this.story,
    this.audio,
    this.video,
    this.settings = const PlaybackSettings(),
    this.onSettingsChanged,
    this.resumable,
    this.onProgress,
    this.archiveMode = false,
    this.initialCommandIndex,
    this.initialChoiceOverrides = const {},
    this.archiveNotice,
    this.collections,
    this.chapterName = '',
    this.storyTitle = '',
    this.storyPath,
    this.scriptHash,
  });
  final PreparedStory story;
  final StoryAudio? audio;

  /// 可注入的视频输出；测试或特殊宿主可传 [NoopStoryVideo]。缺省时按
  /// 平台能力选择：有官方 video_player 实现的平台用 [VideoPlayerStoryVideo]，
  /// 其余平台降级为 Noop 并记录诊断。
  final StoryVideo? video;
  final PlaybackSettings settings;

  /// 播放器内切换到剧本阅读模式调整排版偏好时回传持久化。
  final ValueChanged<PlaybackSettings>? onSettingsChanged;

  /// 可选恢复点：存在时开始画面额外提供「从上次继续」入口，
  /// 点击后才校验并恢复；不传入或进度失效时仅可从头播放。
  final PlaybackProgress? resumable;
  final Future<void> Function(PlaybackCheckpoint?)? onProgress;

  /// 档案回放在用户明确继续观看前，不产生任何观看进度写入。
  final bool archiveMode;
  final int? initialCommandIndex;

  /// 初始跳转经过分支决策时需选中的选项值覆盖表（由剧本阅读模式传入）。
  final Map<int, String> initialChoiceOverrides;
  final String? archiveNotice;

  /// 可选个人收藏仓库；存在时开放播放器内摘录台词功能。
  final CollectionsStore? collections;
  final String chapterName;
  final String storyTitle;
  final String? storyPath;
  final String? scriptHash;
  @override
  State<StoryPlayer> createState() => _StoryPlayerState();
}

class _StoryPlayerState extends State<StoryPlayer> with WidgetsBindingObserver {
  late final StoryEngine engine;
  final Map<Uri, ui.Image> textures = {};
  final Map<String, FxAsset> effectAssets = {};
  final Map<String, ui.Image> sprites = {};
  ui.FragmentShader? slideMaskShader;
  ui.Image? slideMask;
  static const fontFamily = 'StoryNotoSans';
  bool ready = false;
  bool _showingHistory = false;
  bool _readingScript = false;
  bool _wasPausedBeforeScript = false;
  late PlaybackSettings _settings = widget.settings;
  int _fastForwarding = 0;
  bool _resumeFailed = false, _progressErrorReported = false;

  late bool _archiveMode;
  String? _archiveNotice;
  Future<void>? _seekQueue;
  int _seekRevision = 0;
  int _savedRevision = 0;
  bool _scrubbing = false;
  double? _scrubPosition;

  bool _fineScrubbing = false;

  /// seek 黑闪：规格 §5-A8，100ms 入 / 180ms 出，掩盖确定性重放的瞬跳。
  bool _seekFlash = false;

  bool _progressHovered = false, _previewVisible = false;
  StoryStopPoint? _displayedPreviewStop;
  Timer? _previewDebounce, _previewShowTimer, _previewDismissTimer;
  StoryStopPoint? _previewStop;
  double? _scrubDragOriginX, _scrubDragOriginY;
  double _scrubStartPosition = 0;
  double _finePull = 0;

  /// 进度条自动隐藏（播放中让位给剧情）：顶部交互后显示约 3 秒，
  /// 无操作则淡出；拖动/黑闪/悬停期间保持显示。
  bool _progressRevealed = true;
  bool _topAreaHovered = false;

  int _lastCursor = 0;
  Timer? _progressHideTimer;
  static const _progressHideDelay = Duration(seconds: 3);

  /// 长按快进档位与换挡步长：每下滑一步（64 逻辑像素）提升一档。
  static const _fastForwardSpeeds = [2, 4, 8, 16];
  static const _fastForwardSlideStep = 64.0;
  Offset? _fastForwardOrigin;

  @override
  void initState() {
    super.initState();
    _archiveMode = widget.archiveMode;
    _archiveNotice = widget.archiveNotice;
    WidgetsBinding.instance.addObserver(this);
    unawaited(
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
    engine = StoryEngine(
      widget.story.document.script,
      variables: widget.story.catalog.variables,
      effectAssets: effectAssets,
      typingInterval: Duration(milliseconds: widget.settings.typingMs.round()),
      autoWaitSeconds: widget.settings.autoDelay,
      doctorName: widget.settings.effectiveDoctorName,
      video:
          widget.video ??
          _createVideoOutput(widget.story.catalog, widget.story.assets),
      audio:
          widget.audio ??
          JustAudioOutput(
            widget.story.catalog,
            widget.story.assets,
            masterVolume: widget.settings.master,
            bgmVolume: widget.settings.bgm,
            sfxVolume: widget.settings.sfx,
            resolveSource: widget.story.audioResolver,
            onWarning: (message) {
              if (mounted) {
                engine.warn(message);
                setState(() {});
              }
            },
          ),
      characterArtSize: (name) {
        final art = widget.story.catalog.character(name);
        return art == null ? null : Offset(art.size.width, art.size.height);
      },
      imageNaturalWidth: (key) {
        final uri = widget.story.catalog.image(key, kind: 'images');
        return textures[uri]?.width.toDouble();
      },
    );
    engine.warnings.addAll(widget.story.warnings);
    engine.addListener(_progressChanged);
    unawaited(_prepare());
  }

  /// 平台能力选择：官方 video_player 支持 Android/iOS/macOS/Web；
  /// Windows 由 video_player_win（Media Foundation）补齐；Linux 无官方或
  /// 轻量实现，降级为 Noop 并在诊断中说明。
  StoryVideo _createVideoOutput(MediaCatalog catalog, AssetStore assets) {
    final supported =
        kIsWeb ||
        [
          TargetPlatform.android,
          TargetPlatform.iOS,
          TargetPlatform.macOS,
          TargetPlatform.windows,
        ].contains(defaultTargetPlatform);
    if (supported) {
      return VideoPlayerStoryVideo(
        catalog,
        assets,
        volume: widget.settings.master,
        onWarning: (message) {
          if (mounted) {
            engine.warn(message);
            setState(() {});
          }
        },
      );
    }
    return NoopStoryVideo(
      reason: 'Linux 平台暂无剧情内嵌视频的官方或轻量播放器实现，视频段落已跳过',
      // 显式注入的 Noop 同样要把跳过诊断回传引擎，与引擎默认 Noop 一致。
      onWarning: (message) {
        if (mounted) {
          engine.warn(message);
          setState(() {});
        }
      },
    );
  }

  Future<void> _prepareEffects() async {
    if (storyFxRoot.isEmpty) return;
    late final FxLoader loader;
    try {
      loader = FxLoader(storyFxRoot, widget.story.assets);
    } catch (e) {
      engine.warn('特效目录配置失败：$e');
      return;
    }
    final names = <String>{};
    for (final c in widget.story.document.script.commands) {
      if ((c.tag == 'bgeffect' || c.tag == 'effect') &&
          c.value('name').isNotEmpty) {
        try {
          names.add(
            resolveFxName(c.value('name'), widget.story.catalog.variables),
          );
        } catch (e) {
          engine.warn('特效名称解析失败：$e');
        }
      }
    }
    for (final name in names) {
      final decoded = <Uri, ui.Image>{};
      try {
        final asset = await loader.load(name);
        if (!mounted) return;
        for (final file in asset.textures) {
          final uri = asset.textureUri(file);
          final codec = await ui.instantiateImageCodec(await loader.bytes(uri));
          try {
            decoded[uri] = (await codec.getNextFrame()).image;
          } finally {
            codec.dispose();
          }
          if (!mounted) return;
        }
        effectAssets[name] = asset;
        textures.addAll(decoded);
        decoded.clear();
      } catch (e) {
        if (mounted) engine.warn('特效 $name 加载失败：$e');
      } finally {
        for (final image in decoded.values) {
          image.dispose();
        }
      }
    }
  }

  Future<void> _prepare() async {
    await _prepareEffects();
    if (!mounted) return;
    final imageUris = <Uri>{};
    for (final ref in widget.story.catalog.collect(
      widget.story.document.script,
      [],
    )) {
      if (const {
        AssetKind.music,
        AssetKind.sfx,
        AssetKind.video,
      }.contains(ref.kind)) {
        continue;
      }
      for (final file in ref.files) {
        imageUris.add(file.uri);
      }
    }
    for (final uri in imageUris) {
      final bytes =
          widget.story.localBytes[uri] ?? widget.story.assets.peek(uri);
      if (bytes == null) continue;
      try {
        final codec = await ui.instantiateImageCodec(bytes);
        final frame = await codec.getNextFrame();
        codec.dispose();
        if (!mounted) {
          frame.image.dispose();
          return;
        }
        textures[uri] = frame.image;
      } catch (e) {
        engine.warn('图片解码失败：$uri：$e');
      }
    }
    try {
      slideMaskShader = (await ui.FragmentProgram.fromAsset(
        'assets/shaders/slide_mask.frag',
      )).fragmentShader();
      final data = await rootBundle.load(MediaCatalog.slideMaskAsset);
      final codec = await ui.instantiateImageCodec(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      slideMask = (await codec.getNextFrame()).image;
      codec.dispose();
    } catch (e) {
      engine.warn('滑动遮罩加载失败：$e');
    }
    for (final entry in _spriteAssets.entries) {
      try {
        final data = await rootBundle.load(entry.value);
        final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        sprites[entry.key] = (await codec.getNextFrame()).image;
        codec.dispose();
      } catch (e) {
        engine.warn('界面贴图加载失败：${entry.key}：$e');
      }
    }
    try {
      await (FontLoader(
        fontFamily,
      )..addFont(rootBundle.load(MediaCatalog.fontAsset))).load();
    } catch (e) {
      engine.warn('字体加载失败：$e');
    }
    if (!mounted) return;
    if (widget.initialCommandIndex != null) {
      final reached = await engine.seekToCommand(
        widget.initialCommandIndex!,
        choiceOverrides: widget.initialChoiceOverrides,
      );
      if (!mounted) return;
      if (!reached) {
        await engine.restart();
        if (_archiveMode) {
          _archiveNotice = '所选台词无法在默认分支中定位，已回到剧情开头。';
        }
      }
    }
    if (!mounted) return;
    setState(() => ready = true);
    _progressChanged();
  }

  /// 校验可选恢复点并沿断点重放；失效时复用播放器内的断点失效界面。
  Future<void> _resumeFromCheckpoint() async {
    final saved = widget.resumable;
    if (saved == null) return;
    try {
      if (!saved.matches(widget.story.document.script)) {
        throw const FormatException('观看断点已失效');
      }
      await engine.restore(saved.checkpoint);
    } catch (_) {
      _resumeFailed = true;
      engine.theaterMode = false;

      if (mounted) setState(() {});
      return;
    }
    if (mounted) _progressChanged();
  }

  /// 参考播放器 widget 内嵌的 UI 贴图；用于地点印章、通讯窗口与相框。
  static const _spriteAssets = {
    'stamp_back_shadow': 'assets/images/prts_ui/stamp_back_shadow.png',
    'stamp_back_gradient': 'assets/images/prts_ui/stamp_back_gradient.png',
    'stamp_frame_outer': 'assets/images/prts_ui/stamp_frame_outer.png',
    'stamp_frame_inner': 'assets/images/prts_ui/stamp_frame_inner.png',
    'stamp_icon_back': 'assets/images/prts_ui/icon_back.png',
    'stamp_icon_comps': 'assets/images/prts_ui/stamp_icon_comps.png',
    'stamp_icon_start': 'assets/images/prts_ui/stamp_icon_start.png',
    'interlude_icon_back': 'assets/images/prts_ui/icon_back.png',
    'interlude_common_frame':
        'assets/images/prts_ui/interlude_common_frame.png',
    'interlude_gradient_v': 'assets/images/prts_ui/interlude_gradient_v.png',
    'showitem_photo_frame': 'assets/images/prts_ui/showitem_photo_frame.png',
    'showitem_cutin_header': 'assets/images/prts_ui/showitem_cutin_header.png',
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _fastForwardEnd();
    _cancelScrub();
    _progressHideTimer?.cancel();
    if (state != AppLifecycleState.resumed) {
      unawaited(_saveProgress(force: true));
      // 切后台暂停剧情视频（音频/动画保持既有后台行为）：初始化窗口的
      // 意图式暂停会阻止控制器就绪后自动开播。
      unawaited(engine.video.pause());
    } else {
      // 引擎全局暂停（用户手动暂停）时不抢着恢复。
      if (!engine.paused) unawaited(engine.video.resume());
    }
  }

  void _progressChanged() {
    unawaited(_saveProgress());
    if (!_scrubbing && !_seekFlash && engine.cursor != _lastCursor) {
      _scrubPosition = null;
    }
    // 开始播放的头几秒展示进度条（功能可发现性），随后自动让位给剧情。
    if (_lastCursor == 0 && engine.cursor > 0 && _progressRevealed) {
      _scheduleProgressHide();
    }
    _lastCursor = engine.cursor;
  }

  bool get _progressDisabled =>
      !ready ||
      engine.cursor == 0 ||
      engine.finished ||
      engine.state.metadata.isVideoOnly ||
      engine.state.choices.isNotEmpty;

  /// 进度条当前的可见态：拖动、黑闪与用户主动呼出任一成立即显示。
  bool get _progressActive => _scrubbing || _seekFlash || _progressRevealed;

  /// 呼出进度条并重新计时。
  void _revealProgress() {
    _progressHideTimer?.cancel();
    if (mounted && !_progressRevealed) {
      setState(() => _progressRevealed = true);
    }
    _scheduleProgressHide();
  }

  void _scheduleProgressHide() {
    _progressHideTimer?.cancel();
    _progressHideTimer = Timer(_progressHideDelay, () {
      if (!mounted) return;
      // 拖动或悬停中延后重试。
      if (_scrubbing || _topAreaHovered) {
        _scheduleProgressHide();
        return;
      }
      if (_seekFlash) return;
      if (_progressRevealed) setState(() => _progressRevealed = false);
    });
  }

  StoryStopPoint? _nearestStop(double position) {
    final points = engine.stopPoints;
    if (points.isEmpty) return null;
    final target = position * engine.script.commands.length - 1;
    var low = 0, high = points.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (points[middle].commandIndex < target) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    if (low == 0) return points.first;
    if (low == points.length) return points.last;
    final before = points[low - 1], after = points[low];
    return target - before.commandIndex <= after.commandIndex - target
        ? before
        : after;
  }

  /// [seekToPointer] 仅为单击跳转服务：按下点即映射为位置；
  /// 按住拖动（粗扫）走增量映射——起始比例 + Δx，拖回原位即可恢复原位置。
  void _startScrub(
    DragStartDetails details,
    double width, {
    bool seekToPointer = false,
  }) {
    if (_progressDisabled) return;

    _previewDebounce?.cancel();
    _previewShowTimer?.cancel();
    _previewDismissTimer?.cancel();
    _revealProgress();
    _scrubbing = true;
    _fineScrubbing = false;
    _finePull = 0;
    _scrubDragOriginX = details.localPosition.dx;
    _scrubDragOriginY = details.localPosition.dy;
    _scrubStartPosition = _scrubPosition ?? engine.progress;
    _previewStop = null;
    _displayedPreviewStop = null;
    _previewVisible = false;
    _previewShowTimer = Timer(const Duration(milliseconds: 200), () {
      if (!mounted || !_scrubbing) return;
      setState(() => _previewVisible = true);
    });
    _setScrubPosition(
      seekToPointer
          ? (details.localPosition.dx / width).clamp(0.0, 1.0)
          : _scrubStartPosition,
    );
  }

  void _updateFineScrub(DragUpdateDetails details, double width) {
    if (width <= 0 || _scrubPosition == null) return;

    // 精细深度随累积纵向位移变化：下拉加深、上滑回拉变浅。
    // 只有在回拉把深度拉回 0 时才退出精细模式；横向滑动因 dy≈0 不会
    // 误触退出（修复移动端"左右扫一下即恢复非精细"的问题）。退出时
    // 以当前手柄位置重新建立粗扫基准，避免跳点。
    _finePull = (_finePull + details.delta.dy).clamp(0.0, 110.0);
    if (_finePull <= 0) {
      _fineScrubbing = false;
      _scrubStartPosition = _scrubPosition!;
      _scrubDragOriginX = details.localPosition.dx;
      _scrubDragOriginY = details.localPosition.dy;
      setState(() {});
      return;
    }

    final depth = (_finePull / 110).clamp(0.0, 1.0);
    final eased = 1 - math.pow(1 - depth, 3).toDouble();
    final sensitivity = 1 - .82 * eased;
    _setScrubPosition(
      (_scrubPosition! + details.delta.dx / width * sensitivity).clamp(
        0.0,
        1.0,
      ),
    );
  }

  void _setScrubPosition(double position) {
    final stop = _nearestStop(position);
    final changedStop = stop?.commandIndex != _previewStop?.commandIndex;
    setState(() {
      _scrubPosition = position;
      _previewStop = stop;
    });
    if (!changedStop) return;
    _previewDebounce?.cancel();
    if (stop == null) {
      setState(() => _displayedPreviewStop = null);
      return;
    }
    _previewDebounce = Timer(const Duration(milliseconds: 80), () {
      if (!mounted ||
          !_scrubbing ||
          _previewStop?.commandIndex != stop.commandIndex) {
        return;
      }
      setState(() => _displayedPreviewStop = stop);
    });
  }

  /// 粗扫增量映射：位置 = 起始比例 + 手指相对按下点的水平位移（§1 位置层）。
  void _applyCoarseScrub(DragUpdateDetails details, double width) {
    if (_progressDisabled || width <= 0) return;
    final originX = _scrubDragOriginX;
    if (originX == null || _scrubPosition == null) return;
    _setScrubPosition(
      (_scrubStartPosition + (details.localPosition.dx - originX) / width)
          .clamp(0.0, 1.0),
    );
  }

  void _startFineScrub() {
    if (!_scrubbing || _fineScrubbing) return;
    _fineScrubbing = true;
    _finePull = 0;
  }

  void _dismissPreview() {
    _previewDebounce?.cancel();
    _previewShowTimer?.cancel();
    _previewDismissTimer?.cancel();
    if (mounted && _previewVisible) setState(() => _previewVisible = false);
    _previewDismissTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted || _scrubbing) return;
      setState(() {
        _previewStop = null;
        _displayedPreviewStop = null;
      });
    });
  }

  void _finishScrub() {
    if (!_scrubbing) return;
    final position = _scrubPosition ?? engine.progress;
    final target = _nearestStop(position);
    setState(() {
      _scrubbing = false;
      _fineScrubbing = false;
      _finePull = 0;
      _scrubDragOriginX = null;
      _scrubDragOriginY = null;
      if (target == null) _scrubPosition = null;
    });
    _dismissPreview();
    if (target == null ||
        (!_seekFlash && target.commandIndex == _currentStop?.commandIndex)) {
      _revealProgress();
      return;
    }
    unawaited(_seekWithFlash(target.commandIndex, preserveScrubPosition: true));
  }

  /// 统一的 seek 通道：黑闪 100ms 入 → 确定性重放 → 黑闪 180ms 出（§5-A8）。
  /// 进度条松手、单击轨道、Log 行跳转与剧本阅读模式跳转共用。
  Future<void> _seekWithFlash(
    int commandIndex, {
    bool preserveScrubPosition = false,
    Map<int, String> choiceOverrides = const {},
  }) {
    final revision = ++_seekRevision;
    if (!preserveScrubPosition && !_scrubbing) _scrubPosition = null;
    final previous = _seekQueue;
    final operation = previous == null
        ? _performSeekWithFlash(
            commandIndex,
            revision,
            choiceOverrides: choiceOverrides,
          )
        : previous.then(
            (_) => _performSeekWithFlash(
              commandIndex,
              revision,
              choiceOverrides: choiceOverrides,
            ),
          );
    _seekQueue = operation;
    return operation;
  }

  Future<void> _performSeekWithFlash(
    int commandIndex,
    int revision, {
    Map<int, String> choiceOverrides = const {},
  }) async {
    if (!mounted) return;

    setState(() => _seekFlash = true);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final ok = await engine.seekToCommand(
      commandIndex,
      choiceOverrides: choiceOverrides,
    );

    if (!mounted) return;
    if (!ok) {
      engine.warn('第 ${commandIndex + 1} 条命令附近无法跳转：可能存在无法自动抉择的全禁用分支。');
      AkToast.show(context, '该处剧情暂不支持跳转', tone: AkToastTone.warning);
    }
    setState(() => _seekFlash = false);
    // 快速连拖时旧回调不得清掉新的拖动位置。
    if (_scrubbing || revision != _seekRevision) return;
    if (!ok) setState(() => _scrubPosition = null);
    _revealProgress();
  }

  void _cancelScrub() {
    if (!_scrubbing) return;

    setState(() {
      _scrubbing = false;
      _fineScrubbing = false;
      _finePull = 0;
      _scrubDragOriginX = null;
      _scrubDragOriginY = null;
      _scrubPosition = null;
    });
    _dismissPreview();

    _revealProgress();
  }

  /// 跨句滚动切换（§3-B）：新卡 translateY(60%→0) 淡入，旧卡 translateY(0→−115%) 淡出。
  /// AnimatedSwitcher 对新旧 child 共用本 builder，按 key 判定方向。
  Widget _rollTransition(
    Widget child,
    Animation<double> animation, {
    required Key incomingKey,
  }) {
    final isIncoming = child.key == incomingKey;
    final slide = isIncoming
        ? Tween<Offset>(begin: const Offset(0, .6), end: Offset.zero)
        : Tween<Offset>(begin: Offset.zero, end: const Offset(0, -1.15));
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: slide.animate(animation),
        child: RepaintBoundary(child: child),
      ),
    );
  }

  /// 信息区锁高布局（§3 callout「LayoutBuilder 锁高，交叠期间不跳动」）：
  /// Stack 尺寸只由当前新卡决定，旧卡贴顶摆放且超出部分由 Stack 裁剪——
  /// 旧卡滚出不会侵入画面区，新卡下方也不留黑块。
  Widget _previewStackLayout(
    Widget? currentChild,
    List<Widget> previousChildren,
  ) => Stack(
    alignment: Alignment.topLeft,
    clipBehavior: Clip.hardEdge,
    children: [
      for (final previous in previousChildren)
        Positioned(top: 0, left: 0, child: previous),
      if (currentChild != null)
        Align(alignment: Alignment.topLeft, child: currentChild),
    ],
  );

  StageState _previewStageState(StoryStopPoint point) {
    final state = StageState();
    if (point.background.isNotEmpty) {
      // fit 传摘要记录的 screenadapt（空串 = 不缩放），与真实舞台一致（所见即所得）。
      state.backgrounds.add(
        StageImage(point.background, fit: point.backgroundFit),
      );
    }
    state.characters.addAll([
      for (final character in point.characters)
        StageCharacter(character.slot, character.name)
          ..brightness = character.brightness,
    ]);
    return state;
  }

  /// 当前正在播放的停顿点序号（1 起始）；无障碍播报与排序行共用。
  StoryStopPoint? get _currentStop {
    if (engine.cursor == 0 || engine.state.history.isEmpty) return null;
    int? stopIndex;
    for (final line in engine.state.history) {
      if (line.stopCommandIndex != null) stopIndex = line.stopCommandIndex;
    }
    if (stopIndex == null) return null;
    final points = engine.stopPoints;
    var low = 0, high = points.length;
    while (low < high) {
      final middle = (low + high) >> 1;
      if (points[middle].commandIndex < stopIndex) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low < points.length && points[low].commandIndex == stopIndex
        ? points[low]
        : null;
  }

  /// 无障碍（§6）：Slider 语义，value 为句序号；前后停顿点可开调操作。
  void _seekRelativeStop(int offset) {
    final current = _currentStop;
    final points = engine.stopPoints;
    if (points.isEmpty || _progressDisabled) return;
    var index = current == null
        ? -1
        : points.indexWhere((p) => p.commandIndex == current.commandIndex);
    if (index < 0) index = 0;
    final target = (index + offset).clamp(0, points.length - 1);
    unawaited(_seekWithFlash(points[target].commandIndex));
  }

  Widget _buildProgressBar() => AkHudScope(
    child: AnimatedBuilder(
      animation: engine,
      builder: (context, _) {
        final hud = AkControlTheme.colorsOf(context);
        final disabled = _progressDisabled;
        final position = _scrubPosition ?? engine.progress;
        final previewStop = _displayedPreviewStop;
        final previewState = previewStop == null
            ? null
            : _previewStageState(previewStop);
        // 精细展开跟手连续（§5-A5）：深度 0→1 驱动轨道厚度 10→22 与面板下移。
        final fineDepth = (_finePull / 110).clamp(0.0, 1.0);
        final fineEased = 1 - math.pow(1 - fineDepth, 3).toDouble();
        final fineSensitivity = 1 - .82 * fineEased;
        final targetThickness = _scrubbing
            ? 10 + 12 * fineDepth
            : _progressHovered
            ? 6.0
            : 4.0;
        final currentStop = _currentStop;
        final stopPoints = engine.stopPoints;
        return MouseRegion(
          onEnter: (_) {
            _revealProgress();
            if (!_progressHovered) setState(() => _progressHovered = true);
          },
          onExit: (_) {
            if (_progressHovered) setState(() => _progressHovered = false);
          },
          child: AnimatedOpacity(
            key: const Key('story-progress-fade'),
            // 剧场模式与未开始完全不显示；其余隐藏态只受自动隐藏控制，
            // choices/结束等禁用态沿用 .35 半透明告知。
            opacity:
                engine.theaterMode ||
                    !ready ||
                    engine.cursor == 0 ||
                    !_progressActive
                ? 0
                : (disabled ? .35 : 1),
            duration: const Duration(milliseconds: 200),
            child: IgnorePointer(
              ignoring: engine.theaterMode,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: MediaQuery.sizeOf(context).width * .025,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) => Semantics(
                    label: '剧情进度',
                    value: currentStop == null || stopPoints.isEmpty
                        ? '未开始'
                        : '第 ${currentStop.ordinal} / ${stopPoints.length} 句',
                    increasedValue: '跳到下一句',
                    decreasedValue: '跳到上一句',
                    onIncrease: disabled ? null : () => _seekRelativeStop(1),
                    onDecrease: disabled ? null : () => _seekRelativeStop(-1),
                    child: GestureDetector(
                      key: const Key('story-progress-hit-area'),
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onTapUp: disabled
                          ? null
                          : (details) {
                              // 隐藏态轻点只呼出不跳转（防误触）；
                              // 显示态轻点才跳转到附近的停顿点。
                              if (!_progressActive) {
                                _revealProgress();
                                return;
                              }
                              _startScrub(
                                DragStartDetails(
                                  localPosition: details.localPosition,
                                ),
                                constraints.maxWidth,
                                seekToPointer: true,
                              );
                              _finishScrub();
                            },
                      onPanStart: disabled
                          ? null
                          : (details) => _startScrub(
                              DragStartDetails(
                                localPosition: details.localPosition,
                              ),
                              constraints.maxWidth,
                            ),
                      onPanUpdate: disabled
                          ? null
                          : (details) {
                              final originY = _scrubDragOriginY;
                              if (!_fineScrubbing &&
                                  originY != null &&
                                  details.localPosition.dy - originY > 24) {
                                _startFineScrub();
                              }
                              if (_fineScrubbing) {
                                _updateFineScrub(details, constraints.maxWidth);
                              } else {
                                _applyCoarseScrub(
                                  details,
                                  constraints.maxWidth,
                                );
                              }
                            },
                      onPanEnd: disabled ? null : (_) => _finishScrub(),
                      onPanCancel: _cancelScrub,
                      child: SizedBox(
                        height: _scrubbing ? 200 : 28,
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Align(
                              alignment: Alignment.topCenter,
                              child: SizedBox(
                                key: const Key('story-progress-track'),
                                width: double.infinity,
                                height: 28,
                                child: TweenAnimationBuilder<double>(
                                  tween: Tween<double>(
                                    begin: 4,
                                    end: targetThickness,
                                  ),
                                  // 精细跟手时不加缓动；按下展开 120ms（§5-A2），hover 增厚 80ms（§5-A1）。
                                  duration: Duration(
                                    milliseconds: _scrubbing
                                        ? (fineDepth > 0 ? 0 : 120)
                                        : 80,
                                  ),
                                  curve: Curves.easeOutCubic,
                                  builder: (context, thickness, _) {
                                    final thumbRadius = thickness <= 10
                                        ? 4 + (thickness - 4) * 2 / 3
                                        : 8 + (thickness - 10) / 6;
                                    return CustomPaint(
                                      painter: _ProgressTrackPainter(
                                        value: position,
                                        disabled: disabled,
                                        thickness: thickness,
                                        thumbRadius: thumbRadius,
                                        colors: hud,
                                        // 精细模式刻度点（S2）：随展开淡入。
                                        tickAlpha: _fineScrubbing
                                            ? fineEased
                                            : 0,
                                        tickFractions: [
                                          for (final stop in stopPoints)
                                            (stop.commandIndex + 1) /
                                                engine.script.commands.length,
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ),
                            if (_fineScrubbing)
                              Positioned(
                                key: const Key('story-fine-tag'),
                                left: 0,
                                top: 30,
                                child: IgnorePointer(
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: hud.bgCanvas,
                                      border: Border.all(
                                        color: hud.borderSubtle,
                                      ),
                                      borderRadius: AkRadius.none,
                                    ),
                                    child: Text(
                                      // 实时倍率（§5-A5）：1.0 → 0.18 随下拉深度连续变化。
                                      '精细定位 · 灵敏度 ×${fineSensitivity.toStringAsFixed(2)} · 拉得越深越慢',
                                      style: TextStyle(
                                        fontFamily: AkTypography.sans,
                                        color: hud.fgSecondary,
                                        fontSize: AkTypography.overline,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            if (previewStop != null)
                              AnimatedPositioned(
                                // 跟手连续：精细展开时卡宽 22%→32%、下沉 36→68px（S2/§5-A5）。
                                duration: Duration(
                                  milliseconds: _fineScrubbing ? 0 : 120,
                                ),
                                curve: Curves.easeOutCubic,
                                left:
                                    ((constraints.maxWidth * position) -
                                            constraints.maxWidth *
                                                (.11 + .05 * fineDepth))
                                        .clamp(
                                          0.0,
                                          constraints.maxWidth *
                                              (.78 - .10 * fineDepth),
                                        ),
                                top: 36 + 32 * fineDepth,
                                child: IgnorePointer(
                                  child: AnimatedOpacity(
                                    opacity: _previewVisible && _scrubbing
                                        ? 1
                                        : 0,
                                    duration: Duration(
                                      milliseconds: _scrubbing ? 200 : 220,
                                    ),
                                    curve: Curves.easeOut,
                                    child: AnimatedScale(
                                      scale: _previewVisible && _scrubbing
                                          ? 1
                                          : .97,
                                      duration: Duration(
                                        milliseconds: _scrubbing ? 200 : 220,
                                      ),
                                      curve: Curves.easeOutCubic,
                                      alignment: Alignment.topCenter,
                                      child: Container(
                                        width:
                                            constraints.maxWidth *
                                            (.22 + .10 * fineDepth),
                                        decoration: BoxDecoration(
                                          color: hud.bgSurface,
                                          border: Border.all(
                                            color: hud.borderStrong,
                                          ),
                                          borderRadius: AkRadius.none,
                                          boxShadow: hud.shadowLg,
                                        ),
                                        clipBehavior: Clip.antiAlias,
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            AspectRatio(
                                              aspectRatio: 16 / 9,
                                              child: AnimatedSwitcher(
                                                duration: const Duration(
                                                  milliseconds: 160,
                                                ),
                                                switchInCurve:
                                                    Curves.easeOutCubic,
                                                switchOutCurve: Curves.easeOut,
                                                // 滚动式切换（§3-B）：新卡自下方 60% 滑入，
                                                // 旧卡向上 -115% 滚出；交叠期 RepaintBoundary
                                                // 隔离两块 1280x720 画面，避免快扫掉帧。
                                                transitionBuilder:
                                                    (
                                                      child,
                                                      animation,
                                                    ) => _rollTransition(
                                                      child,
                                                      animation,
                                                      // 黑幕态与画面态 key 不同，入场方向都要按「新卡」判定。
                                                      incomingKey:
                                                          previewStop
                                                              .blockerDark
                                                          ? ValueKey(
                                                              'blocker-${previewStop.commandIndex}',
                                                            )
                                                          : ValueKey(
                                                              previewStop
                                                                  .commandIndex,
                                                            ),
                                                    ),
                                                child: previewStop.blockerDark
                                                    ? DecoratedBox(
                                                        key: ValueKey(
                                                          'blocker-${previewStop.commandIndex}',
                                                        ),
                                                        decoration:
                                                            const BoxDecoration(
                                                              color:
                                                                  Colors.black,
                                                            ),
                                                        child: Center(
                                                          child: Text(
                                                            '黑幕演出',
                                                            style: TextStyle(
                                                              fontFamily:
                                                                  AkTypography
                                                                      .sans,
                                                              color:
                                                                  hud.fgMuted,
                                                              fontSize:
                                                                  AkTypography
                                                                      .md,
                                                            ),
                                                          ),
                                                        ),
                                                      )
                                                    : FittedBox(
                                                        key: ValueKey(
                                                          previewStop
                                                              .commandIndex,
                                                        ),
                                                        fit: BoxFit.cover,
                                                        child: SizedBox(
                                                          width: 1280,
                                                          height: 720,
                                                          child: CustomPaint(
                                                            key: const Key(
                                                              'story-progress-preview-stage',
                                                            ),
                                                            size: const Size(
                                                              1280,
                                                              720,
                                                            ),
                                                            painter: StagePainter(
                                                              previewState!,
                                                              widget
                                                                  .story
                                                                  .catalog,
                                                              textures,
                                                              slideMask,
                                                              slideMaskShader,
                                                              sprites,
                                                              fontFamily:
                                                                  fontFamily,
                                                            ),
                                                          ),
                                                        ),
                                                      ),
                                              ),
                                            ),
                                            Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 12,
                                                    vertical: 8,
                                                  ),
                                              child: AnimatedSwitcher(
                                                duration: const Duration(
                                                  milliseconds: 160,
                                                ),
                                                switchInCurve:
                                                    Curves.easeOutCubic,
                                                switchOutCurve: Curves.easeOut,
                                                layoutBuilder:
                                                    _previewStackLayout,
                                                transitionBuilder:
                                                    (
                                                      child,
                                                      animation,
                                                    ) => _rollTransition(
                                                      child,
                                                      animation,
                                                      incomingKey: ValueKey(
                                                        'preview-text-${previewStop.commandIndex}',
                                                      ),
                                                    ),
                                                // 无障碍（§6）：缩影卡台词同步 liveRegion。
                                                // key 必须挂在 AnimatedSwitcher 的直接 child 上，
                                                // 否则跨句不触发切换、滚动方向判定也会失效。
                                                child: Semantics(
                                                  key: ValueKey(
                                                    'preview-text-${previewStop.commandIndex}',
                                                  ),
                                                  liveRegion: true,
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .stretch,
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Text(
                                                        '第 ${previewStop.ordinal} / ${stopPoints.length} 句',
                                                        style: TextStyle(
                                                          fontFamily:
                                                              AkTypography.sans,
                                                          color: hud.fgMuted,
                                                          fontSize: AkTypography
                                                              .overline,
                                                          height: 1.2,
                                                        ),
                                                      ),
                                                      const SizedBox(height: 2),
                                                      Text(
                                                        '${previewStop.speaker.isEmpty ? '剧情' : previewStop.speaker}\n${previewStop.text}',
                                                        maxLines: 4,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style: TextStyle(
                                                          fontFamily:
                                                              AkTypography.sans,
                                                          color: hud.fg,
                                                          fontSize:
                                                              AkTypography.sm,
                                                          height: 1.25,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    ),
  );

  Future<void> _confirmSkipVideo(Object session) async {
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkHudScope(
        child: AkDialog(
          title: '跳过视频播放？',
          size: AkDialogSize.sm,
          showCloseButton: false,
          actions: [
            AkButton(
              label: '取消',
              variant: AkButtonVariant.ghost,
              onPressed: () => Navigator.pop(context, false),
            ),
            AkButton(
              label: '跳过',
              variant: AkButtonVariant.primary,
              onPressed: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
    if (mounted && confirmed == true) await engine.skipVideo(session);
  }

  Future<void> _continueFromArchive() async {
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkHudScope(
        child: AkDialog(
          title: '从这里继续观看？',
          size: AkDialogSize.sm,
          showCloseButton: false,
          content: Text(
            '继续后会保存当前观看进度，并替换本篇原有的观看断点。',
            style: TextStyle(
              fontFamily: AkTypography.sans,
              fontSize: AkTypography.md,
              color: AkSemantic.hudOverlay.fgSecondary,
              height: AkTypography.lhBody,
            ),
          ),
          actions: [
            AkButton(
              label: '取消',
              variant: AkButtonVariant.ghost,
              onPressed: () => Navigator.pop(context, false),
            ),
            AkButton(
              label: '继续观看',
              variant: AkButtonVariant.primary,
              onPressed: () => Navigator.pop(context, true),
            ),
          ],
        ),
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _archiveMode = false);
    _savedRevision = -2;
    await _saveProgress(force: true);
  }

  Future<void> _saveProgress({bool force = false}) async {
    if (_archiveMode) return;
    if (!ready ||
        _resumeFailed ||
        widget.onProgress == null ||
        engine.checkpointRevision == 0) {
      return;
    }
    final revision = engine.finished ? -1 : engine.checkpointRevision;
    if (!force && revision == _savedRevision) return;
    final checkpoint = engine.checkpoint;
    if (!engine.finished && checkpoint == null) return;
    _savedRevision = revision;
    try {
      await widget.onProgress!(checkpoint);
    } catch (_) {
      if (mounted && !_progressErrorReported) {
        _progressErrorReported = true;
        engine.warn('无法保存观看进度，请检查存储权限或剩余空间。');
        AkToast.show(
          context,
          '观看进度保存失败，请检查存储权限或剩余空间。',
          tone: AkToastTone.danger,
        );
      }
    }
  }

  String get _effectiveStoryTitle => widget.storyTitle.isNotEmpty
      ? widget.storyTitle
      : widget.story.document.title;

  String get _effectiveStoryPath => widget.storyPath?.isNotEmpty == true
      ? widget.storyPath!
      : widget.story.document.title;

  String get _shareSourceLabel => widget.chapterName.isEmpty
      ? _effectiveStoryTitle
      : '${widget.chapterName} · $_effectiveStoryTitle';

  QuoteLine _quoteLineFromHistory(DialogueLine item) => QuoteLine(
    commandIndex: item.stopCommandIndex,
    line: item.line,
    type: item.templateSpeaker.trim().isEmpty ? 'narration' : 'dialogue',
    speaker: item.templateSpeaker,
    text: item.templateText,
  );

  QuoteLine? _currentStageQuoteLine() {
    if (engine.state.history.isNotEmpty) {
      return _quoteLineFromHistory(engine.state.history.last);
    }
    if (engine.state.dialogueVisible && engine.state.text.trim().isNotEmpty) {
      final speaker = engine.state.rawSpeaker.isNotEmpty
          ? engine.state.rawSpeaker
          : engine.state.speaker;
      final text = engine.state.rawText.isNotEmpty
          ? engine.state.rawText
          : engine.state.text;
      return QuoteLine(
        type: speaker.trim().isEmpty ? 'narration' : 'dialogue',
        speaker: speaker,
        text: text,
      );
    }
    final subtitle = engine.state.subtitle;
    if (subtitle != null &&
        subtitle.visible &&
        subtitle.text.trim().isNotEmpty) {
      return QuoteLine(type: 'subtitle', text: subtitle.templateText);
    }
    for (final sticker in engine.state.stickers.values) {
      if (sticker.visible && sticker.text.trim().isNotEmpty) {
        return QuoteLine(type: 'subtitle', text: sticker.templateText);
      }
    }
    return null;
  }

  StageCaptureContext _captureStageContext() => StageCaptureContext(
    state: engine.state,
    catalog: widget.story.catalog,
    textures: textures,
    slideMask: slideMask,
    slideMaskShader: slideMaskShader,
    sprites: sprites,
    fontFamily: fontFamily,
  );

  Future<void> _bookmarkLines(
    List<QuoteLine> lines, {
    List<QuoteLine>? candidateLines,
    Set<int>? initialSelectedIndices,
  }) async {
    final collections = widget.collections;
    if (collections == null || lines.isEmpty) return;
    _fastForwardEnd();
    final wasPaused = engine.paused;
    if (!wasPaused) await engine.setPaused(true);
    try {
      if (!mounted) return;
      final result = await showQuoteEditorDialog(
        context: context,
        sourceLabel: _shareSourceLabel,
        selectedLines: lines,
        candidateLines: candidateLines,
        initialSelectedIndices: initialSelectedIndices,
        suggestedTags: collections.allTags,
        doctorName: widget.settings.effectiveDoctorName,
        hudScope: true,
      );
      if (result == null || !mounted) return;
      try {
        await collections.saveQuote(
          storyPath: _effectiveStoryPath,
          chapterName: widget.chapterName,
          storyTitle: _effectiveStoryTitle,
          scriptHash: widget.scriptHash,
          lines: result.lines,
          note: result.note,
          tags: result.tags,
        );
        if (mounted) {
          AkToast.show(context, '已收藏到台词摘录本', tone: AkToastTone.success);
        }
      } catch (_) {
        if (mounted) {
          AkToast.show(
            context,
            '摘录保存失败，请检查存储权限或稍后重试',
            tone: AkToastTone.danger,
          );
        }
      }
    } finally {
      if (!wasPaused && mounted && engine.paused) {
        await engine.setPaused(false);
      }
    }
  }

  Future<void> _copyCurrentStageLine() async {
    final current = _currentStageQuoteLine();
    if (current == null) {
      AkToast.show(context, '当前画面暂无可复制的台词', tone: AkToastTone.info);
      return;
    }
    final doctor = widget.settings.effectiveDoctorName;
    final speaker = StoryEngine.replaceNickname(current.speaker, doctor).trim();
    final text = StoryEngine.plainText(
      StoryEngine.replaceNickname(current.text, doctor),
    );
    final payload = speaker.isEmpty ? text : '$speaker：$text';
    try {
      await Clipboard.setData(ClipboardData(text: payload));
      if (mounted) {
        AkToast.show(context, '已复制当前台词', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  List<AkMenuEntry<String>> _stageContextMenuEntries() {
    if (!ready ||
        _resumeFailed ||
        _readingScript ||
        _showingHistory ||
        engine.videoSession != null) {
      return const [];
    }
    if (engine.theaterMode) {
      return const [
        AkMenuEntry.header('剧场模式'),
        AkMenuEntry(
          value: 'exit_theater',
          icon: Icons.visibility_outlined,
          label: '退出剧场模式',
        ),
      ];
    }
    if (engine.cursor == 0 || engine.finished) {
      final canResume =
          !_archiveMode &&
          widget.resumable != null &&
          engine.cursor == 0 &&
          !engine.finished;
      return [
        const AkMenuEntry.header('剧场演出'),
        AkMenuEntry(
          value: 'start_or_restart',
          icon: engine.finished ? Icons.replay : Icons.play_arrow,
          label: engine.finished ? '重新播放' : '开始播放',
        ),
        if (canResume)
          const AkMenuEntry(
            value: 'resume',
            icon: Icons.history,
            label: '从上次继续',
          ),
        const AkMenuEntry.divider(),
        const AkMenuEntry(
          value: 'script_mode',
          icon: Icons.menu_book_outlined,
          label: '切换剧本模式',
        ),
      ];
    }
    final currentLine = _currentStageQuoteLine();
    return [
      const AkMenuEntry.header('剧场控制'),
      AkMenuEntry(
        value: 'toggle_pause',
        icon: engine.paused ? Icons.play_arrow : Icons.pause,
        label: engine.paused ? '继续播放' : '暂停播放',
      ),
      AkMenuEntry(
        value: 'toggle_auto',
        icon: engine.autoMode != 'default'
            ? Icons.touch_app
            : Icons.play_circle_outline,
        label: engine.autoMode != 'default' ? '切换为手动播放' : '开启自动播放',
        enabled: engine.state.metadata.isAutoable,
      ),
      AkMenuEntry(
        value: 'reveal_progress',
        icon: Icons.linear_scale,
        label: '呼出进度条',
        enabled: !_progressDisabled,
      ),
      const AkMenuEntry.divider(),
      const AkMenuEntry(value: 'history', icon: Icons.history, label: '查看对话记录'),
      const AkMenuEntry(
        value: 'script_mode',
        icon: Icons.menu_book_outlined,
        label: '切换剧本模式',
      ),
      const AkMenuEntry.divider(),
      if (widget.collections != null)
        AkMenuEntry(
          value: 'bookmark',
          icon: Icons.bookmark_add_outlined,
          label: '摘录当前台词…',
          enabled: currentLine != null,
        ),
      const AkMenuEntry(
        value: 'screenshot',
        icon: Icons.photo_camera_outlined,
        label: '舞台截图 / 分享图…',
      ),
      AkMenuEntry(
        value: 'copy_line',
        icon: Icons.copy_outlined,
        label: '复制当前台词',
        enabled: currentLine != null,
      ),
      if (_archiveMode) ...[
        const AkMenuEntry.divider(),
        const AkMenuEntry(
          value: 'continue_archive',
          icon: Icons.play_circle_outline,
          label: '从这里继续观看…',
        ),
      ],
    ];
  }

  void _handleStageContextAction(String action) {
    switch (action) {
      case 'exit_theater':
        engine.theaterMode = false;
        if (mounted) setState(() {});
      case 'start_or_restart':
        if (engine.finished) {
          unawaited(engine.restart());
        } else {
          unawaited(engine.start());
        }
      case 'resume':
        unawaited(_resumeFromCheckpoint());
      case 'toggle_pause':
        unawaited(engine.setPaused(!engine.paused));
      case 'toggle_auto':
        if (engine.state.metadata.isAutoable) {
          engine.setAutoMode(
            engine.autoMode == 'default' ? 'button_auto' : 'default',
          );
        }
      case 'reveal_progress':
        _revealProgress();
      case 'history':
        unawaited(_showLog());
      case 'script_mode':
        unawaited(_enterScriptMode());
      case 'bookmark':
        unawaited(_bookmarkCurrentLine());
      case 'screenshot':
        unawaited(_openStageShare());
      case 'copy_line':
        unawaited(_copyCurrentStageLine());
      case 'continue_archive':
        unawaited(_continueFromArchive());
    }
  }

  Future<void> _bookmarkCurrentLine() async {
    final current = _currentStageQuoteLine();
    if (current == null) {
      AkToast.show(context, '当前画面暂无可摘录的台词', tone: AkToastTone.info);
      return;
    }
    final history = engine.state.history;
    List<QuoteLine>? candidates;
    Set<int>? initialIndices;
    if (history.length > 1) {
      final start = math.max(0, history.length - 12);
      candidates = [
        for (var i = start; i < history.length; i++)
          _quoteLineFromHistory(history[i]),
      ];
      initialIndices = {candidates.length - 1};
    }
    await _bookmarkLines(
      [current],
      candidateLines: candidates,
      initialSelectedIndices: initialIndices,
    );
  }

  Future<void> _openStageShare({List<QuoteLine>? customLines}) async {
    _fastForwardEnd();
    final wasPaused = engine.paused;
    if (!wasPaused) await engine.setPaused(true);
    try {
      if (!mounted) return;
      final current = _currentStageQuoteLine();
      final truncated =
          customLines != null && customLines.length > kMaxStageCinemaLines;
      final lines = customLines != null
          ? customLines.take(kMaxStageCinemaLines).toList()
          : <QuoteLine>[?current];
      if (truncated) {
        AkToast.show(
          context,
          '电影长图最多拼接 $kMaxStageCinemaLines 句，已自动取前 $kMaxStageCinemaLines 句',
          tone: AkToastTone.info,
        );
      }
      await showQuoteShareDialog(
        context: context,
        lines: lines,
        sourceLabel: _shareSourceLabel,
        doctorName: widget.settings.effectiveDoctorName,
        stageCapture: _captureStageContext(),
        hudScope: true,
      );
    } finally {
      if (!wasPaused && mounted && engine.paused) {
        await engine.setPaused(false);
      }
    }
  }

  Future<void> _showLog({
    bool diagnostics = false,
    bool startMultiSelect = false,
  }) async {
    _fastForwardEnd();
    if (!mounted) return;
    if (diagnostics) {
      var copyStatus = '复制全部';
      await showAkBottomSheet<void>(
        context: context,
        builder: (context) => AkHudScope(
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .8,
            child: StatefulBuilder(
              builder: (context, setCopyState) {
                final c = AkControlTheme.colorsOf(context);
                return AkBottomSheet(
                  title: '资源与指令诊断',
                  padding: EdgeInsets.zero,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AkIconButton(
                        tooltip: copyStatus,
                        size: AkControlSize.sm,
                        onPressed: engine.warnings.isEmpty
                            ? null
                            : () async {
                                try {
                                  await Clipboard.setData(
                                    ClipboardData(
                                      text: engine.warnings.join('\n'),
                                    ),
                                  );
                                  if (context.mounted) {
                                    setCopyState(() => copyStatus = '已复制全部');
                                  }
                                } catch (_) {
                                  if (context.mounted) {
                                    setCopyState(() => copyStatus = '复制失败，请重试');
                                  }
                                }
                              },
                        icon: copyStatus == '已复制全部' ? Icons.check : Icons.copy,
                      ),
                      const SizedBox(width: 4),
                      AkIconButton(
                        tooltip: '关闭',
                        size: AkControlSize.sm,
                        onPressed: () => Navigator.pop(context),
                        icon: Icons.close,
                      ),
                    ],
                  ),
                  child: ListView(
                    padding: const EdgeInsets.all(AkSpacing.s4),
                    children: [
                      for (final message in engine.warnings)
                        Padding(
                          padding: const EdgeInsets.only(bottom: AkSpacing.s3),
                          child: SelectableText(
                            message,
                            style: TextStyle(
                              fontFamily: AkTypography.sans,
                              fontSize: AkTypography.md,
                              color: c.fg,
                              height: 1.5,
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
    } else {
      setState(() => _showingHistory = true);
      List<QuoteLine>? pendingBookmark;
      List<QuoteLine>? pendingShare;
      await showGeneralDialog<void>(
        context: context,
        barrierColor: AkSemantic.hudOverlay.bgOverlay,
        transitionDuration: const Duration(milliseconds: 150),
        pageBuilder: (context, _, _) => AkHudScope(
          child: _DialogueHistory(
            history: engine.state.history,
            fontFamily: fontFamily,
            canBookmark: widget.collections != null,
            initialMultiSelect: startMultiSelect,
            onSelect: (line) async {
              Navigator.of(context).pop();
              final target = line.stopCommandIndex;
              if (target == null) return;
              // Log 跳转与进度条走同一 seek 通道（§4）：黑闪 + 确定性重放。
              await _seekWithFlash(target);
            },
            onBookmarkLines: widget.collections == null
                ? null
                : (selected) {
                    pendingBookmark = [
                      for (final line in selected) _quoteLineFromHistory(line),
                    ];
                    Navigator.of(context).pop();
                  },
            onShareLines: (selected) {
              pendingShare = [
                for (final line in selected) _quoteLineFromHistory(line),
              ];
              Navigator.of(context).pop();
            },
          ),
        ),
      );
      if (mounted) setState(() => _showingHistory = false);
      if (!mounted) return;
      if (pendingBookmark != null && pendingBookmark!.isNotEmpty) {
        await _bookmarkLines(pendingBookmark!);
      } else if (pendingShare != null && pendingShare!.isNotEmpty) {
        await _openStageShare(customLines: pendingShare);
      }
    }
  }

  void _setFastForward(int multiplier) {
    if (!mounted || _fastForwarding == multiplier) return;
    engine.setFastForward(multiplier);
    setState(() => _fastForwarding = multiplier);
  }

  /// 长按开始：进入 2 倍速快进；手动模式下剧情也会自动推进。
  void _fastForwardStart(Offset globalPosition) {
    _fastForwardOrigin = globalPosition;
    _setFastForward(2);
  }

  /// 按住下滑换挡：每下滑一步提升一档，上滑回退。
  void _fastForwardMove(Offset globalPosition) {
    final origin = _fastForwardOrigin;
    if (origin == null || _fastForwarding == 0) return;
    final level = ((globalPosition.dy - origin.dy) / _fastForwardSlideStep)
        .clamp(0.0, 3.0)
        .toInt();
    _setFastForward(_fastForwardSpeeds[level]);
  }

  void _fastForwardEnd() {
    _fastForwardOrigin = null;
    _setFastForward(0);
  }

  int? get _currentScriptCommandIndex {
    for (var i = engine.state.history.length - 1; i >= 0; i--) {
      final stop = engine.state.history[i].stopCommandIndex;
      if (stop != null) return stop;
    }
    return engine.cursor > 0 ? engine.cursor - 1 : null;
  }

  Future<void> _enterScriptMode() async {
    if (_readingScript || !ready || _resumeFailed) return;
    _fastForwardEnd();
    _cancelScrub();
    _wasPausedBeforeScript = engine.paused;
    if (!_wasPausedBeforeScript) {
      await engine.setPaused(true);
    }
    if (!mounted) return;
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    setState(() => _readingScript = true);
  }

  Future<void> _exitScriptMode({ScriptJumpTarget? jumpTarget}) async {
    if (!_readingScript) return;
    unawaited(
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    unawaited(
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
    );
    setState(() => _readingScript = false);
    if (jumpTarget != null) {
      if (engine.state.metadata.isVideoOnly) {
        if (engine.paused) await engine.setPaused(false);
        return;
      }
      await _seekWithFlash(
        jumpTarget.commandIndex,
        choiceOverrides: jumpTarget.choiceOverrides,
      );
      if (mounted && engine.paused) {
        await engine.setPaused(false);
      }
      return;
    }
    if (!_wasPausedBeforeScript && mounted && engine.paused) {
      await engine.setPaused(false);
    }
  }

  void _updateReaderSettings(PlaybackSettings next) {
    setState(() => _settings = next);
    widget.onSettingsChanged?.call(next);
  }

  Widget _overlayButton({
    Key? key,
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
    bool badge = false,
    bool selected = false,
  }) {
    final hud = AkSemantic.hudOverlay;
    final button = AkIconButton(
      key: key,
      tooltip: tooltip,
      icon: icon,
      onPressed: onPressed,
      size: AkControlSize.md,
      selected: selected,
      color: selected ? hud.accent : hud.fg,
    );
    if (!badge) return button;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        button,
        Positioned(
          right: 4,
          top: 4,
          child: IgnorePointer(
            child: Container(width: 6, height: 6, color: hud.badgeNew),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: !_readingScript,
    onPopInvokedWithResult: (didPop, _) {
      if (didPop) {
        unawaited(_saveProgress(force: true));
      } else if (_readingScript) {
        unawaited(_exitScriptMode());
      }
    },
    child: Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        alignment: Alignment.center,
        children: [
          if (ready && !_resumeFailed)
            Positioned.fill(
              child: Offstage(
                offstage: _readingScript,
                // 舞台长按已绑定变速快进，右键菜单严格禁用长按触发，仅响应桌面鼠标右键。
                child: AkHudScope(
                  child: AkContextMenuRegion<String>(
                    key: const Key('player-stage-context'),
                    enabled: !_readingScript && !_showingHistory,
                    enableLongPress: false,
                    onBeforeOpen: (_) {
                      _fastForwardEnd();
                      _cancelScrub();
                    },
                    itemBuilder: (context, _) => _stageContextMenuEntries(),
                    onSelected: _handleStageContextAction,
                    child: AnimatedOpacity(
                      opacity: _scrubbing ? .55 : 1,
                      duration: const Duration(milliseconds: 120),
                      child: StoryStage(
                        engine: engine,
                        catalog: widget.story.catalog,
                        textures: textures,
                        slideMask: slideMask,
                        slideMaskShader: slideMaskShader,
                        sprites: sprites,
                        fontFamily: fontFamily,
                        showDialogue: !_showingHistory,
                        onFastForwardStart: _fastForwardStart,
                        onFastForwardMove: _fastForwardMove,
                        onFastForwardEnd: _fastForwardEnd,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          // 剧情内嵌视频覆盖层（[Video] 指令）：黑底全屏、按原比例居中，
          // 盖住舞台与对白，但让位给进度条、顶部工具条与 seek 黑闪层。
          // 点击穿透到舞台：引擎播放视频时 advance 无效，与参考端一致。
          Positioned.fill(
            child: Offstage(
              offstage: _readingScript,
              child: IgnorePointer(
                child: engine.video.buildSurface() ?? const SizedBox.shrink(),
              ),
            ),
          ),
          if (!ready)
            AkHudScope(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const AkSpinner(size: 32),
                    const SizedBox(height: AkSpacing.s4),
                    Text(
                      '正在解码演出资源…',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.md,
                        color: AkSemantic.hudOverlay.fg,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else if (_resumeFailed)
            AkHudScope(
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '观看断点已失效，无法恢复原观看位置。',
                      style: TextStyle(
                        fontFamily: AkTypography.sans,
                        fontSize: AkTypography.md,
                        color: AkSemantic.hudOverlay.fg,
                      ),
                    ),
                    const SizedBox(height: AkSpacing.s3),
                    AkButton(
                      label: '从头观看',
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.md,
                      onPressed: () async {
                        await engine.restart();
                        if (!mounted) return;
                        setState(() => _resumeFailed = false);
                        _progressChanged();
                      },
                    ),
                  ],
                ),
              ),
            )
          else
            AkHudScope(
              child: AnimatedBuilder(
                animation: engine,
                builder: (context, _) {
                  if (engine.cursor != 0 && !engine.finished) {
                    return const SizedBox.shrink();
                  }
                  final canResume =
                      !_archiveMode &&
                      widget.resumable != null &&
                      engine.cursor == 0 &&
                      !engine.finished;
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      AkButton(
                        variant: AkButtonVariant.primary,
                        size: AkControlSize.lg,
                        onPressed: engine.finished
                            ? engine.restart
                            : engine.start,
                        icon: engine.finished ? Icons.replay : Icons.play_arrow,
                        label: engine.finished ? '重新播放' : '开始播放',
                      ),
                      if (canResume) ...[
                        const SizedBox(height: AkSpacing.s3),
                        AkButton(
                          variant: AkButtonVariant.outline,
                          size: AkControlSize.md,
                          onPressed: _resumeFromCheckpoint,
                          icon: Icons.history,
                          label: '从上次继续',
                        ),
                      ],
                    ],
                  );
                },
              ),
            ),
          AnimatedPositioned(
            // 工具条正下方 8px（S0）：固定偏移 = 安全区 + 56 + 8，
            // 与窗口高宽比解耦，桌面窗口化不与工具条错位。
            // 精细态 duration 0 直接跟手；进出用 160ms 过渡（§5-A5）。
            duration: Duration(milliseconds: _fineScrubbing ? 0 : 160),
            curve: Curves.easeOut,
            left: 0,
            right: 0,
            top:
                MediaQuery.paddingOf(context).top +
                64 +
                36 * (_finePull / 110).clamp(0.0, 1.0),
            child: _buildProgressBar(),
          ),
          if (_fastForwarding > 0)
            Positioned.fill(
              child: IgnorePointer(
                child: AkHudScope(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(right: AkSpacing.s6),
                      child: _FastForwardSpeedPanel(selected: _fastForwarding),
                    ),
                  ),
                ),
              ),
            ),
          // seek 黑闪层（§5-A8）：100ms linear 入 / 180ms ease-out 出，最顶层。
          Positioned.fill(
            child: IgnorePointer(
              child: AnimatedOpacity(
                key: const Key('story-seek-flash'),
                opacity: _seekFlash ? 1 : 0,
                duration: Duration(milliseconds: _seekFlash ? 100 : 180),
                curve: _seekFlash ? Curves.linear : Curves.easeOut,
                child: const ColoredBox(color: Colors.black),
              ),
            ),
          ),
          // 顶部宽热区（工具条同高）：桌面鼠标移入即呼出进度条，
          // 轻点工具条空白同样呼出；不拦截工具条按钮，也不覆盖进度条条带。
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: MediaQuery.paddingOf(context).top + 64,
            child: MouseRegion(
              onEnter: (_) {
                _topAreaHovered = true;
                _revealProgress();
              },
              onExit: (_) {
                _topAreaHovered = false;
                _scheduleProgressHide();
              },
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _revealProgress,
                child: const SizedBox.expand(),
              ),
            ),
          ),
          AkHudScope(
            child: AnimatedBuilder(
              animation: engine,
              builder: (context, _) {
                final videoSession = engine.videoSession;
                final hideToolbar = engine.theaterMode && videoSession == null;
                return AnimatedOpacity(
                  opacity: hideToolbar ? 0 : 1,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: hideToolbar,
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AkSpacing.s2,
                            vertical: AkSpacing.s1,
                          ),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              if (!engine.theaterMode)
                                _overlayButton(
                                  tooltip: '退出播放器',
                                  icon: Icons.arrow_back,
                                  onPressed: () => Navigator.pop(context),
                                )
                              else
                                const SizedBox.shrink(),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  if (!engine.theaterMode) ...[
                                    if (ready && !_resumeFailed) ...[
                                      AkMenuButton<String>(
                                        key: const Key(
                                          'player-excerpt-share-btn',
                                        ),
                                        tooltip: '摘录与截图',
                                        mobileSheetTitle: '摘录与截图',
                                        icon:
                                            Icons.collections_bookmark_outlined,
                                        size: AkControlSize.md,
                                        onSelected: (action) =>
                                            switch (action) {
                                              'bookmark' => unawaited(
                                                _bookmarkCurrentLine(),
                                              ),
                                              'screenshot' => unawaited(
                                                _openStageShare(),
                                              ),
                                              'cinema' => unawaited(
                                                _showLog(
                                                  startMultiSelect: true,
                                                ),
                                              ),
                                              _ => null,
                                            },
                                        itemBuilder: (context) => [
                                          if (widget.collections != null)
                                            AkMenuEntry(
                                              value: 'bookmark',
                                              icon: Icons.bookmark_add_outlined,
                                              label: '摘录当前台词…',
                                              enabled:
                                                  _currentStageQuoteLine() !=
                                                  null,
                                            ),
                                          const AkMenuEntry(
                                            value: 'screenshot',
                                            icon: Icons.photo_camera_outlined,
                                            label: '舞台截图 / 分享图…',
                                          ),
                                          AkMenuEntry(
                                            value: 'cinema',
                                            icon: Icons.view_day_outlined,
                                            label: '多句电影长图…',
                                            enabled:
                                                engine.state.history.isNotEmpty,
                                          ),
                                        ],
                                      ),
                                      const SizedBox(width: AkSpacing.s1),
                                      _overlayButton(
                                        key: const Key(
                                          'player-script-mode-btn',
                                        ),
                                        tooltip: '剧本模式',
                                        icon: Icons.menu_book_outlined,
                                        onPressed: () =>
                                            unawaited(_enterScriptMode()),
                                      ),
                                      const SizedBox(width: AkSpacing.s1),
                                    ],
                                    _overlayButton(
                                      tooltip: '对话记录',
                                      icon: Icons.history,
                                      onPressed: () => _showLog(),
                                    ),
                                    const SizedBox(width: AkSpacing.s1),
                                    _overlayButton(
                                      tooltip: '资源与指令诊断',
                                      icon: Icons.info_outline,
                                      onPressed: () =>
                                          _showLog(diagnostics: true),
                                      badge: engine.warnings.isNotEmpty,
                                    ),
                                    const SizedBox(width: AkSpacing.s1),
                                    _overlayButton(
                                      tooltip: engine.autoMode != 'default'
                                          ? '自动播放：开启'
                                          : '手动播放：开启',
                                      icon: engine.autoMode != 'default'
                                          ? Icons.play_circle_outline
                                          : Icons.touch_app,
                                      selected: engine.autoMode != 'default',
                                      onPressed:
                                          !engine.state.metadata.isAutoable
                                          ? null
                                          : () => engine.setAutoMode(
                                              engine.autoMode == 'default'
                                                  ? 'button_auto'
                                                  : 'default',
                                            ),
                                    ),
                                  ],
                                  if (videoSession != null) ...[
                                    const SizedBox(width: AkSpacing.s1),
                                    _overlayButton(
                                      tooltip: '跳过视频',
                                      icon: Icons.skip_next,
                                      onPressed: () =>
                                          _confirmSkipVideo(videoSession),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          if (_archiveMode && ready && !_readingScript)
            Positioned(
              left: AkSpacing.s4,
              right: AkSpacing.s4,
              top: MediaQuery.paddingOf(context).top + 104,
              child: AkHudScope(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: ColoredBox(
                      color: AkSemantic.hudOverlay.bgSurface,
                      child: AkNotice(
                        text: '档案回放 · 不保存进度\n${_archiveNotice ?? ''}',
                        tone: AkNoticeTone.info,
                        trailing: AkButton(
                          label: '继续观看',
                          variant: AkButtonVariant.outline,
                          size: AkControlSize.sm,
                          onPressed: _continueFromArchive,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (_readingScript)
            Positioned.fill(
              child: ScriptReaderView(
                key: const Key('player-script-reader-view'),
                story: widget.story,
                settings: _settings,
                onSettingsChanged: _updateReaderSettings,
                initialCommandIndex: _currentScriptCommandIndex,
                fromTheater: true,
                preloadedTextures: textures,
                collections: widget.collections,
                chapterName: widget.chapterName,
                storyTitle: _effectiveStoryTitle,
                storyPath: _effectiveStoryPath,
                scriptHash: widget.scriptHash,
                onClose: () => unawaited(_exitScriptMode()),
                onJumpToTheater: (target) =>
                    _exitScriptMode(jumpTarget: target),
              ),
            ),
        ],
      ),
    ),
  );

  @override
  void dispose() {
    _previewDebounce?.cancel();
    _previewShowTimer?.cancel();
    _previewDismissTimer?.cancel();
    _progressHideTimer?.cancel();
    unawaited(_saveProgress());
    engine.removeListener(_progressChanged);
    slideMaskShader?.dispose();
    slideMask?.dispose();
    for (final texture in sprites.values) {
      texture.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    engine.dispose();
    for (final texture in textures.values) {
      texture.dispose();
    }
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    super.dispose();
  }
}

class _ProgressTrackPainter extends CustomPainter {
  const _ProgressTrackPainter({
    required this.value,
    required this.disabled,
    required this.thickness,
    required this.thumbRadius,
    this.colors = AkSemantic.hudOverlay,
    this.tickAlpha = 0,
    this.tickFractions = const [],
  });

  final double value, thickness, thumbRadius, tickAlpha;
  final bool disabled;
  final AkSemantic colors;

  /// 精细模式下的停顿点刻度位置（命令比例），仅 tickAlpha > 0 时绘制。
  final List<double> tickFractions;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.height / 2;
    final activeX = (size.width * value).clamp(0.0, size.width);
    final track = Paint()
      ..color = colors.borderSubtle
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(
      Offset.zero.translate(0, center),
      Offset(size.width, center),
      track,
    );
    final active = Paint()
      ..color = disabled ? colors.fgDisabled : colors.accent
      ..strokeWidth = thickness
      ..strokeCap = StrokeCap.butt;
    canvas.drawLine(Offset(0, center), Offset(activeX, center), active);
    if (tickAlpha > 0) {
      // 停顿点刻度（S2）：3px 白点、50% 透明度，随精细展开淡入；
      // 相邻间距不足 6px 自动降采样，避免长剧密集刻度糊成一串。
      final tick = Paint()
        ..color = colors.bgInverse.withValues(alpha: .5 * tickAlpha);
      var lastX = -6.0;
      for (final fraction in tickFractions) {
        final x = size.width * fraction;
        if (x - lastX < 6) continue;
        lastX = x;
        canvas.drawCircle(Offset(x, center), 1.5, tick);
      }
    }
    final thumbSide = thumbRadius * 2;
    canvas.drawRect(
      Rect.fromCenter(
        center: Offset(activeX, center),
        width: thumbSide,
        height: thumbSide,
      ),
      Paint()..color = disabled ? colors.fgMuted : colors.bgInverse,
    );
  }

  @override
  bool shouldRepaint(_ProgressTrackPainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.disabled != disabled ||
      oldDelegate.thickness != thickness ||
      oldDelegate.thumbRadius != thumbRadius ||
      oldDelegate.colors != colors ||
      oldDelegate.tickAlpha != tickAlpha ||
      oldDelegate.tickFractions.length != tickFractions.length;
}

class _DialogueHistory extends StatefulWidget {
  const _DialogueHistory({
    required this.history,
    required this.fontFamily,
    required this.onSelect,
    this.canBookmark = false,
    this.initialMultiSelect = false,
    this.onBookmarkLines,
    this.onShareLines,
  });

  final List<DialogueLine> history;
  final String fontFamily;
  final Future<void> Function(DialogueLine line) onSelect;
  final bool canBookmark;
  final bool initialMultiSelect;
  final ValueChanged<List<DialogueLine>>? onBookmarkLines;
  final ValueChanged<List<DialogueLine>>? onShareLines;

  @override
  State<_DialogueHistory> createState() => _DialogueHistoryState();
}

class _DialogueHistoryState extends State<_DialogueHistory> {
  final _scrollController = ScrollController();

  /// hover 中的显示行索引（reverse 列表索引，0 为最新一行）。
  int? _hoveredIndex;
  late bool _multiSelect =
      widget.initialMultiSelect && widget.history.isNotEmpty;

  /// 多选模式下存储正向历史下标（0 为最早一句）。
  final Set<int> _selectedHistoryIndices = {};

  @override
  void initState() {
    super.initState();
    if (_multiSelect && widget.history.isNotEmpty) {
      // 默认选中最近 2 句（若有），方便用户直接微调生成多句电影长图。
      final count = math.min(2, widget.history.length);
      for (
        var i = widget.history.length - count;
        i < widget.history.length;
        i++
      ) {
        _selectedHistoryIndices.add(i);
      }
    }
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  List<DialogueLine> _orderedSelectedLines() {
    final indices = _selectedHistoryIndices.toList()..sort();
    return [for (final i in indices) widget.history[i]];
  }

  void _toggleSelection(int historyIndex) {
    setState(() {
      if (_selectedHistoryIndices.contains(historyIndex)) {
        _selectedHistoryIndices.remove(historyIndex);
      } else if (_selectedHistoryIndices.length <
          QuoteBookmark.maxLinesPerQuote) {
        _selectedHistoryIndices.add(historyIndex);
      }
    });
  }

  Future<void> _copyHistoryLine(DialogueLine line) async {
    final speaker = line.speaker.trim();
    final text = StoryEngine.plainText(line.text);
    final payload = speaker.isEmpty ? text : '$speaker：$text';
    try {
      await Clipboard.setData(ClipboardData(text: payload));
      if (mounted) {
        AkToast.show(context, '已复制台词', tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hud = AkControlTheme.colorsOf(context);
    return Material(
      type: MaterialType.transparency,
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = math
                .min(constraints.maxWidth / 1280, constraints.maxHeight / 720)
                .clamp(0.65, 2.0);
            final base = storyDialogueStyle(widget.fontFamily)
                .copyWith(fontSize: 24 * scale);
            return Stack(
              children: [
                if (widget.history.isEmpty)
                  Center(child: Text('暂无对话记录', style: base))
                else
                  Scrollbar(
                    controller: _scrollController,
                    thumbVisibility: true,
                    child: ListView.builder(
                      key: const Key('dialogue-history-list'),
                      controller: _scrollController,
                      reverse: true,
                      padding: EdgeInsets.fromLTRB(
                        constraints.maxWidth * .08,
                        72 * scale,
                        constraints.maxWidth * .08,
                        70 * scale,
                      ),
                      itemCount: widget.history.length,
                      itemBuilder: (context, index) {
                        final historyIndex = widget.history.length - 1 - index;
                        final line = widget.history[historyIndex];
                        // reverse 列表第 0 项即最新一行：正在播放的当前句。
                        final isCurrent = index == 0;
                        final jumpable =
                            !_multiSelect &&
                            line.stopCommandIndex != null &&
                            !isCurrent;
                        final isSelected = _selectedHistoryIndices.contains(
                          historyIndex,
                        );
                        final isHovered = _hoveredIndex == index;
                        return AkContextMenuRegion<String>(
                          key: ValueKey('history-row-context-$historyIndex'),
                          enableLongPress: true,
                          itemBuilder: (context, _) {
                            if (_multiSelect) {
                              return [
                                AkMenuEntry.header(
                                  '已选 ${_selectedHistoryIndices.length} 句',
                                ),
                                AkMenuEntry(
                                  value: 'toggle_select',
                                  icon: isSelected
                                      ? Icons.check_box_outline_blank
                                      : Icons.check_box_outlined,
                                  label: isSelected ? '取消选中此句' : '选中此句',
                                ),
                                if (widget.onBookmarkLines != null)
                                  AkMenuEntry(
                                    value: 'bookmark_selected',
                                    icon: Icons.bookmark_add_outlined,
                                    label: '保存段落摘录',
                                    enabled: _selectedHistoryIndices.isNotEmpty,
                                  ),
                                if (widget.onShareLines != null)
                                  AkMenuEntry(
                                    value: 'share_selected',
                                    icon: Icons.view_day_outlined,
                                    label: '生成电影长图',
                                    enabled: _selectedHistoryIndices.isNotEmpty,
                                  ),
                                const AkMenuEntry.divider(),
                                const AkMenuEntry(
                                  value: 'exit_multiselect',
                                  icon: Icons.close,
                                  label: '取消多选',
                                ),
                              ];
                            }
                            return [
                              AkMenuEntry.header(
                                line.speaker.trim().isEmpty
                                    ? '对话记录'
                                    : line.speaker,
                              ),
                              if (jumpable)
                                const AkMenuEntry(
                                  value: 'jump',
                                  icon: Icons.play_arrow,
                                  label: '跳转到此句',
                                ),
                              if (widget.canBookmark &&
                                  widget.onBookmarkLines != null)
                                const AkMenuEntry(
                                  value: 'bookmark',
                                  icon: Icons.bookmark_add_outlined,
                                  label: '摘录此句…',
                                ),
                              if (widget.onShareLines != null)
                                const AkMenuEntry(
                                  value: 'share',
                                  icon: Icons.image_outlined,
                                  label: '生成分享图…',
                                ),
                              const AkMenuEntry(
                                value: 'copy',
                                icon: Icons.copy_outlined,
                                label: '复制台词',
                              ),
                              const AkMenuEntry.divider(),
                              const AkMenuEntry(
                                value: 'multiselect',
                                icon: Icons.checklist_outlined,
                                label: '多选并选中此句',
                              ),
                            ];
                          },
                          onSelected: (action) => switch (action) {
                            'jump' when jumpable => unawaited(
                              widget.onSelect(line),
                            ),
                            'bookmark' when widget.onBookmarkLines != null =>
                              widget.onBookmarkLines!([line]),
                            'share' when widget.onShareLines != null =>
                              widget.onShareLines!([line]),
                            'copy' => unawaited(_copyHistoryLine(line)),
                            'multiselect' => setState(() {
                              _multiSelect = true;
                              _selectedHistoryIndices
                                ..clear()
                                ..add(historyIndex);
                            }),
                            'toggle_select' => _toggleSelection(historyIndex),
                            'bookmark_selected'
                                when widget.onBookmarkLines != null &&
                                    _selectedHistoryIndices.isNotEmpty =>
                              widget.onBookmarkLines!(_orderedSelectedLines()),
                            'share_selected'
                                when widget.onShareLines != null &&
                                    _selectedHistoryIndices.isNotEmpty =>
                              widget.onShareLines!(_orderedSelectedLines()),
                            'exit_multiselect' => setState(() {
                              _multiSelect = false;
                              _selectedHistoryIndices.clear();
                            }),
                            _ => null,
                          },
                          child: MouseRegion(
                            onEnter: jumpable || _multiSelect
                                ? (_) => setState(() => _hoveredIndex = index)
                                : null,
                            onExit: isHovered
                                ? (_) => setState(() => _hoveredIndex = null)
                                : null,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: _multiSelect
                                    ? (isSelected
                                          ? hud.accentSubtle
                                          : (isHovered ? hud.bgHover : null))
                                    : (isCurrent
                                          ? hud.accentSubtle
                                          : (isHovered && jumpable
                                                ? hud.bgHover
                                                : null)),
                              ),
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _multiSelect
                                    ? () => _toggleSelection(historyIndex)
                                    : (jumpable
                                          ? () => widget.onSelect(line)
                                          : null),
                                child: Padding(
                                  padding: EdgeInsets.only(bottom: 22 * scale),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      if (_multiSelect) ...[
                                        Padding(
                                          padding: EdgeInsets.only(
                                            top: 4 * scale,
                                            right: 12 * scale,
                                          ),
                                          child: AkCheckbox(
                                            value: isSelected,
                                            onChanged: (_) =>
                                                _toggleSelection(historyIndex),
                                          ),
                                        ),
                                      ],
                                      SizedBox(
                                        width: constraints.maxWidth * .14,
                                        child: Text(
                                          line.speaker,
                                          textAlign: TextAlign.right,
                                          textScaler: TextScaler.noScaling,
                                          style: base.copyWith(
                                            fontSize: 30 * scale,
                                            color: hud.fgMuted,
                                          ),
                                        ),
                                      ),
                                      SizedBox(width: 32 * scale),
                                      Expanded(
                                        child: Text.rich(
                                          TextSpan(
                                            children: storyTextSpans(
                                              line.text,
                                              line.text.runes.length,
                                              base,
                                            ),
                                          ),
                                          textScaler: TextScaler.noScaling,
                                        ),
                                      ),
                                      if (!_multiSelect &&
                                          (isCurrent ||
                                              (isHovered && jumpable)))
                                        Padding(
                                          padding: EdgeInsets.only(
                                            left: 12 * scale,
                                          ),
                                          child: Text(
                                            isCurrent ? '当前句 ▸' : '跳转 ↵',
                                            style: base.copyWith(
                                              fontSize: 20 * scale,
                                              color: isCurrent
                                                  ? hud.accent
                                                  : hud.fgMuted,
                                            ),
                                          ),
                                        ),
                                      if (!_multiSelect &&
                                          widget.canBookmark &&
                                          widget.onBookmarkLines != null)
                                        Padding(
                                          padding: EdgeInsets.only(
                                            left: 8 * scale,
                                          ),
                                          child: AkIconButton(
                                            tooltip: '摘录此句',
                                            size: AkControlSize.sm,
                                            icon: Icons.bookmark_add_outlined,
                                            color: hud.fgMuted,
                                            onPressed: () =>
                                                widget.onBookmarkLines!([line]),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                Positioned(
                  top: AkSpacing.s1,
                  left: AkSpacing.s2,
                  right: AkSpacing.s2,
                  child: Row(
                    children: [
                      if (widget.history.isNotEmpty) ...[
                        if (!_multiSelect)
                          AkButton(
                            key: const Key('history-multiselect-toggle'),
                            variant: AkButtonVariant.outline,
                            size: AkControlSize.sm,
                            icon: Icons.checklist_outlined,
                            label: '多选摘录 / 长图',
                            onPressed: () => setState(() {
                              _multiSelect = true;
                              if (_selectedHistoryIndices.isEmpty) {
                                _selectedHistoryIndices.add(
                                  widget.history.length - 1,
                                );
                              }
                            }),
                          )
                        else ...[
                          Text(
                            '已选 ${_selectedHistoryIndices.length} 句',
                            style: TextStyle(
                              fontSize: AkTypography.sm,
                              color: hud.fg,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 8),
                          if (widget.onBookmarkLines != null) ...[
                            AkButton(
                              key: const Key('history-bookmark-selected'),
                              variant: AkButtonVariant.outline,
                              size: AkControlSize.sm,
                              icon: Icons.bookmark_add_outlined,
                              label: '保存段落摘录',
                              onPressed: _selectedHistoryIndices.isEmpty
                                  ? null
                                  : () => widget.onBookmarkLines!(
                                      _orderedSelectedLines(),
                                    ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          if (widget.onShareLines != null) ...[
                            AkButton(
                              key: const Key('history-share-selected'),
                              variant: AkButtonVariant.primary,
                              size: AkControlSize.sm,
                              icon: Icons.view_day_outlined,
                              label:
                                  _selectedHistoryIndices.length >
                                      kMaxStageCinemaLines
                                  ? '生成电影长图 (前$kMaxStageCinemaLines句)'
                                  : '生成电影长图',
                              onPressed: _selectedHistoryIndices.isEmpty
                                  ? null
                                  : () => widget.onShareLines!(
                                      _orderedSelectedLines(),
                                    ),
                            ),
                            const SizedBox(width: 6),
                          ],
                          AkButton(
                            variant: AkButtonVariant.ghost,
                            size: AkControlSize.sm,
                            label: '取消多选',
                            onPressed: () => setState(() {
                              _multiSelect = false;
                              _selectedHistoryIndices.clear();
                            }),
                          ),
                        ],
                      ],
                      const Spacer(),
                      AkIconButton(
                        tooltip: '关闭对话记录',
                        size: AkControlSize.md,
                        onPressed: () => Navigator.pop(context),
                        color: hud.fg,
                        icon: Icons.close,
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// 长按快进时的倍速面板：竖向列出 2/4/8/16 倍速，样式对齐官方播放器——
/// 淡灰色半透明边框、框内近乎透明、直角；选中项为略粗的白色框，
/// 仅向右突出并承载快进图标；文字统一白色。
class _FastForwardSpeedPanel extends StatelessWidget {
  const _FastForwardSpeedPanel({required this.selected});

  final int selected;
  static const speeds = [2, 4, 8, 16];
  static const _itemExtent = 44.0;
  static const _width = 108.0;

  /// 选中框向右突出宽度（约为面板宽的 20%）。
  static const _protrusion = 20.0;
  // 官方播放器倍速 HUD 专用透明度（与 story_player_layout_test 样式断言对齐）。
  static final _edgeColor = AkSemantic.hudOverlay.border; // 淡灰描边：白 35%
  static final _panelFill = Colors.black.withValues(alpha: 0x38 / 255);
  static final _frameFill = Colors.black.withValues(alpha: 0x59 / 255);

  @override
  Widget build(BuildContext context) {
    final hud = AkControlTheme.colorsOf(context);
    final selectedIndex = speeds.indexOf(selected);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: const Duration(milliseconds: 120),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(8 * (1 - t), 0),
          child: child,
        ),
      ),
      child: Semantics(
        label: '长按快进中，当前 $selected x倍速，下滑提升倍速',
        liveRegion: true,
        child: SizedBox(
          width: _width,
          height: speeds.length * _itemExtent,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              // 面板主体：左边框、上下边框；右边框避开选中档位，由外凸白框跨越。
              Positioned.fill(
                child: DecoratedBox(
                  key: const Key('fast-forward-speed-panel'),
                  decoration: BoxDecoration(
                    color: _panelFill,
                    border: Border(
                      top: BorderSide(color: _edgeColor),
                      left: BorderSide(color: _edgeColor),
                      bottom: BorderSide(color: _edgeColor),
                    ),
                  ),
                  child: Column(
                    children: [
                      for (final speed in speeds)
                        SizedBox(
                          key: ValueKey('fast-forward-speed-$speed'),
                          width: double.infinity,
                          height: _itemExtent,
                          // 选中档位由下方外凸白框绘制。
                          child: speed == selected
                              ? null
                              : Center(child: _label(speed, hud)),
                        ),
                    ],
                  ),
                ),
              ),
              // 右边框分段补齐：选中档位上下各留空。
              if (selectedIndex > 0)
                Positioned(
                  top: 0,
                  right: 0,
                  width: 1,
                  height: selectedIndex * _itemExtent,
                  child: ColoredBox(color: _edgeColor),
                ),
              if (selectedIndex < speeds.length - 1)
                Positioned(
                  bottom: 0,
                  right: 0,
                  width: 1,
                  height: (speeds.length - selectedIndex - 1) * _itemExtent,
                  child: ColoredBox(color: _edgeColor),
                ),
              // 选中档位：白色 2px 直角框，向右突出并承载快进图标。
              Positioned(
                left: 0,
                top: selectedIndex * _itemExtent,
                width: _width + _protrusion,
                height: _itemExtent,
                child: DecoratedBox(
                  key: const Key('fast-forward-speed-selected-frame'),
                  decoration: BoxDecoration(
                    color: _frameFill,
                    border: Border.all(color: hud.bgInverse, width: 2),
                  ),
                  child: Row(
                    children: [
                      Expanded(child: Center(child: _label(selected, hud))),
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Icon(
                          Icons.fast_forward,
                          size: 20,
                          color: hud.bgInverse,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label(int speed, AkSemantic hud) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(
        '${speed}x',
        style: TextStyle(
          fontFamily: AkTypography.bender,
          fontFamilyFallback: const [AkTypography.sans],
          fontSize: AkTypography.body,
          fontWeight: FontWeight.w700,
          letterSpacing: .5,
          color: hud.bgInverse,
        ),
      ),
      const SizedBox(width: AkSpacing.s1),
      Text(
        '倍速',
        style: TextStyle(
          fontFamily: AkTypography.sans,
          fontSize: AkTypography.overline,
          color: hud.bgInverse,
        ),
      ),
    ],
  );
}

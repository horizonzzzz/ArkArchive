/// 剧情编辑器「全屏试播」的默认范围。
enum EditorPreviewRange { beat, fromBeat, full }

/// 剧情编辑器拖动继承自前序分镜对象时的默认处理策略。
enum EditorInheritedDragAction { ask, override, gotoSource }

/// 剧情馆点击幕次时的默认打开模式：剧场演出或剧本纯文本阅读。
enum StoryOpenMode { theater, script }

/// 剧本阅读模式中选项分支的默认展开策略。
enum ReaderBranchExpandMode { first, all, collapsed }

class PlaybackSettings {
  static const defaultEditorAssetLimitMiB = 1024;
  static const maxEditorAssetLimitMiB = 4096;

  static bool validEditorAssetLimit(Object? value) =>
      value is int && value >= 1 && value <= maxEditorAssetLimitMiB;

  static const defaultDoctorName = '博士';
  static const maxDoctorNameLength = 16;
  static const double minReaderFontSize = 13;
  static const double maxReaderFontSize = 24;
  static const double defaultReaderFontSize = 16;

  /// 规范化博士自定义称呼：去首尾空白、剥离富文本标签并剔除换行与尖括号，按码点限长。
  static String sanitizeDoctorName(String raw) {
    final cleaned = raw
        .replaceAll(
          RegExp(r'</?(?:color|b|i|size)(?:=[^>]*)?>', caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'[\r\n\t<>]'), '')
        .trim();
    if (cleaned.isEmpty) return '';
    final buffer = StringBuffer();
    var count = 0;
    for (final rune in cleaned.runes) {
      if (count >= maxDoctorNameLength) break;
      buffer.writeCharCode(rune);
      count++;
    }
    final result = buffer.toString().trim();
    return result == defaultDoctorName ? '' : result;
  }

  const PlaybackSettings({
    this.master = .8,
    this.bgm = .75,
    this.sfx = .85,
    this.autoDelay = 2,
    this.typingMs = 40,
    this.lightTheme = false,
    this.autoCheckUpdate = true,
    this.doctorName = '',
    this.storyOpenMode = StoryOpenMode.theater,
    this.readerFontSize = defaultReaderFontSize,
    this.readerShowAvatars = true,
    this.readerShowCg = true,
    this.readerBranchExpandMode = ReaderBranchExpandMode.first,
    this.editorPreviewRange = EditorPreviewRange.fromBeat,
    this.editorInheritedDragAction = EditorInheritedDragAction.ask,
    this.editorStageSnap = true,
    this.editorExpandAdvanced = false,
    this.editorExportEmbedPrts = false,
    this.editorAssetLimitMiB = defaultEditorAssetLimitMiB,
    this.editorBoardTimelineRatio = 0.60,
    this.editorTimelinePanelWidth,
    this.editorTimelinePanelCollapsed = false,
    this.editorAgentPanelWidth,
    this.editorFfmpegPath = '',
    this.editorLastProjectId,
  });

  final double master, bgm, sfx, autoDelay, typingMs;
  final bool lightTheme;

  /// 启动应用时是否自动检查新版本（默认开启）。
  final bool autoCheckUpdate;

  /// 自定义博士称呼；空串表示沿用默认「博士」。
  final String doctorName;

  /// 剧情馆点击幕次时的默认打开模式。
  final StoryOpenMode storyOpenMode;

  /// 剧本阅读模式正文字号（逻辑像素，范围 13–24）。
  final double readerFontSize;

  /// 剧本阅读模式是否显示人物头像。
  final bool readerShowAvatars;

  /// 剧本阅读模式是否内联显示 CG / 物品特写缩略图。
  final bool readerShowCg;

  /// 剧本阅读模式选项分支默认展开策略。
  final ReaderBranchExpandMode readerBranchExpandMode;

  /// 剧情演出与摘录展示实际生效的博士称呼。
  String get effectiveDoctorName =>
      doctorName.trim().isEmpty ? defaultDoctorName : doctorName.trim();
  final EditorPreviewRange editorPreviewRange;
  final EditorInheritedDragAction editorInheritedDragAction;
  final bool editorStageSnap;
  final bool editorExpandAdvanced;
  final bool editorExportEmbedPrts;

  /// 单部作品的本地及内嵌素材总量，不含离线剧情缓存。
  final int editorAssetLimitMiB;
  int get editorAssetLimitBytes => editorAssetLimitMiB * 1024 * 1024;

  /// 编排台故事板与可视化轨道的纵向高度比例（故事板占比，范围 0.18–0.82）。
  final double editorBoardTimelineRatio;

  /// 编排台右侧检视面板宽度（null 表示按窗口宽度自适应，拖拽后记录具体像素值）。
  final double? editorTimelinePanelWidth;

  /// 编排台右侧检视面板是否处于折叠状态。
  final bool editorTimelinePanelCollapsed;

  /// 剧情助手栏宽度（null 表示按布局自适应，拖拽后记录具体像素值）。
  final double? editorAgentPanelWidth;

  /// 桌面端视频导出自定义 FFmpeg 可执行文件路径（空串表示自动探测系统 PATH）。
  final String editorFfmpegPath;

  /// 上次在编辑器打开的作品 ID，用于底部 Tab 切回时恢复编辑态。
  final String? editorLastProjectId;

  PlaybackSettings copyWith({
    double? master,
    double? bgm,
    double? sfx,
    double? autoDelay,
    double? typingMs,
    bool? lightTheme,
    bool? autoCheckUpdate,
    String? doctorName,
    StoryOpenMode? storyOpenMode,
    double? readerFontSize,
    bool? readerShowAvatars,
    bool? readerShowCg,
    ReaderBranchExpandMode? readerBranchExpandMode,
    EditorPreviewRange? editorPreviewRange,
    EditorInheritedDragAction? editorInheritedDragAction,
    bool? editorStageSnap,
    bool? editorExpandAdvanced,
    bool? editorExportEmbedPrts,
    int? editorAssetLimitMiB,
    double? editorBoardTimelineRatio,
    double? editorTimelinePanelWidth,
    bool clearEditorTimelinePanelWidth = false,
    double? editorAgentPanelWidth,
    bool clearEditorAgentPanelWidth = false,
    bool? editorTimelinePanelCollapsed,
    String? editorFfmpegPath,
    String? editorLastProjectId,
    bool clearEditorLastProjectId = false,
  }) => PlaybackSettings(
    master: master ?? this.master,
    bgm: bgm ?? this.bgm,
    sfx: sfx ?? this.sfx,
    autoDelay: autoDelay ?? this.autoDelay,
    typingMs: typingMs ?? this.typingMs,
    lightTheme: lightTheme ?? this.lightTheme,
    autoCheckUpdate: autoCheckUpdate ?? this.autoCheckUpdate,
    doctorName: doctorName != null
        ? sanitizeDoctorName(doctorName)
        : this.doctorName,
    storyOpenMode: storyOpenMode ?? this.storyOpenMode,
    readerFontSize: readerFontSize != null
        ? readerFontSize.clamp(minReaderFontSize, maxReaderFontSize).toDouble()
        : this.readerFontSize,
    readerShowAvatars: readerShowAvatars ?? this.readerShowAvatars,
    readerShowCg: readerShowCg ?? this.readerShowCg,
    readerBranchExpandMode:
        readerBranchExpandMode ?? this.readerBranchExpandMode,
    editorPreviewRange: editorPreviewRange ?? this.editorPreviewRange,
    editorInheritedDragAction:
        editorInheritedDragAction ?? this.editorInheritedDragAction,
    editorStageSnap: editorStageSnap ?? this.editorStageSnap,
    editorExpandAdvanced: editorExpandAdvanced ?? this.editorExpandAdvanced,
    editorExportEmbedPrts: editorExportEmbedPrts ?? this.editorExportEmbedPrts,
    editorAssetLimitMiB: validEditorAssetLimit(editorAssetLimitMiB)
        ? editorAssetLimitMiB!
        : this.editorAssetLimitMiB,
    editorBoardTimelineRatio:
        editorBoardTimelineRatio ?? this.editorBoardTimelineRatio,
    editorTimelinePanelWidth: clearEditorTimelinePanelWidth
        ? null
        : (editorTimelinePanelWidth ?? this.editorTimelinePanelWidth),
    editorAgentPanelWidth: clearEditorAgentPanelWidth
        ? null
        : (editorAgentPanelWidth ?? this.editorAgentPanelWidth),
    editorTimelinePanelCollapsed:
        editorTimelinePanelCollapsed ?? this.editorTimelinePanelCollapsed,
    editorFfmpegPath: editorFfmpegPath != null
        ? editorFfmpegPath.trim()
        : this.editorFfmpegPath,
    editorLastProjectId: clearEditorLastProjectId
        ? null
        : (editorLastProjectId ?? this.editorLastProjectId),
  );

  Map<String, Object> toJson() => {
    'master': master,
    'bgm': bgm,
    'sfx': sfx,
    'autoDelay': autoDelay,
    'typingMs': typingMs,
    'lightTheme': lightTheme,
    'autoCheckUpdate': autoCheckUpdate,
    'doctorName': doctorName,
    'storyOpenMode': storyOpenMode.name,
    'readerFontSize': readerFontSize,
    'readerShowAvatars': readerShowAvatars,
    'readerShowCg': readerShowCg,
    'readerBranchExpandMode': readerBranchExpandMode.name,
    'editorPreviewRange': editorPreviewRange.name,
    'editorInheritedDragAction': editorInheritedDragAction.name,
    'editorStageSnap': editorStageSnap,
    'editorExpandAdvanced': editorExpandAdvanced,
    'editorExportEmbedPrts': editorExportEmbedPrts,
    'editorAssetLimitMiB': editorAssetLimitMiB,
    'editorBoardTimelineRatio': editorBoardTimelineRatio,
    'editorTimelinePanelWidth': ?editorTimelinePanelWidth,
    'editorTimelinePanelCollapsed': editorTimelinePanelCollapsed,
    'editorAgentPanelWidth': ?editorAgentPanelWidth,
    'editorFfmpegPath': editorFfmpegPath,
    'editorLastProjectId': ?editorLastProjectId,
  };

  factory PlaybackSettings.fromJson(Map<String, dynamic> json) {
    double value(String key, double fallback, double min, double max) {
      final n = json[key];
      return n is num && n.isFinite ? n.toDouble().clamp(min, max) : fallback;
    }

    double? optionalValue(String key, double min, double max) {
      final n = json[key];
      return n is num && n.isFinite ? n.toDouble().clamp(min, max) : null;
    }

    T enumValue<T extends Enum>(String key, List<T> values, T fallback) {
      final raw = json[key];
      if (raw is String) {
        for (final item in values) {
          if (item.name == raw) return item;
        }
      }
      return fallback;
    }

    return PlaybackSettings(
      master: value('master', .8, 0, 1),
      bgm: value('bgm', .75, 0, 1),
      sfx: value('sfx', .85, 0, 1),
      autoDelay: value('autoDelay', 2, 1, 5),
      typingMs: value('typingMs', 40, 10, 80),
      lightTheme: json['lightTheme'] == true,
      autoCheckUpdate: json['autoCheckUpdate'] is bool
          ? json['autoCheckUpdate'] as bool
          : true,
      doctorName: json['doctorName'] is String
          ? sanitizeDoctorName(json['doctorName'] as String)
          : '',
      storyOpenMode: enumValue(
        'storyOpenMode',
        StoryOpenMode.values,
        StoryOpenMode.theater,
      ),
      readerFontSize: value(
        'readerFontSize',
        defaultReaderFontSize,
        minReaderFontSize,
        maxReaderFontSize,
      ),
      readerShowAvatars: json['readerShowAvatars'] is bool
          ? json['readerShowAvatars'] as bool
          : true,
      readerShowCg: json['readerShowCg'] is bool
          ? json['readerShowCg'] as bool
          : true,
      readerBranchExpandMode: enumValue(
        'readerBranchExpandMode',
        ReaderBranchExpandMode.values,
        ReaderBranchExpandMode.first,
      ),
      editorPreviewRange: enumValue(
        'editorPreviewRange',
        EditorPreviewRange.values,
        EditorPreviewRange.fromBeat,
      ),
      editorInheritedDragAction: enumValue(
        'editorInheritedDragAction',
        EditorInheritedDragAction.values,
        EditorInheritedDragAction.ask,
      ),
      editorStageSnap: json['editorStageSnap'] is bool
          ? json['editorStageSnap'] as bool
          : true,
      editorExpandAdvanced: json['editorExpandAdvanced'] == true,
      editorExportEmbedPrts: json['editorExportEmbedPrts'] == true,
      editorAssetLimitMiB: validEditorAssetLimit(json['editorAssetLimitMiB'])
          ? json['editorAssetLimitMiB'] as int
          : defaultEditorAssetLimitMiB,
      editorBoardTimelineRatio: value(
        'editorBoardTimelineRatio',
        0.60,
        0.18,
        0.82,
      ),
      editorTimelinePanelWidth: optionalValue(
        'editorTimelinePanelWidth',
        280,
        680,
      ),
      editorTimelinePanelCollapsed:
          json['editorTimelinePanelCollapsed'] == true,
      editorAgentPanelWidth: optionalValue(
        'editorAgentPanelWidth',
        300,
        520,
      ),
      editorFfmpegPath: json['editorFfmpegPath'] is String
          ? (json['editorFfmpegPath'] as String).trim()
          : '',
      editorLastProjectId: json['editorLastProjectId'] is String
          ? json['editorLastProjectId'] as String
          : null,
    );
  }
}

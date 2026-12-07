/// 剧情编辑器「全屏试播」的默认范围。
enum EditorPreviewRange { beat, fromBeat, full }

/// 剧情编辑器拖动继承自前序分镜对象时的默认处理策略。
enum EditorInheritedDragAction { ask, override, gotoSource }

class PlaybackSettings {
  const PlaybackSettings({
    this.master = .8,
    this.bgm = .75,
    this.sfx = .85,
    this.autoDelay = 2,
    this.typingMs = 40,
    this.lightTheme = false,
    this.editorPreviewRange = EditorPreviewRange.fromBeat,
    this.editorInheritedDragAction = EditorInheritedDragAction.ask,
    this.editorStageSnap = true,
    this.editorExpandAdvanced = false,
    this.editorExportEmbedPrts = false,
    this.editorBoardTimelineRatio = 0.60,
    this.editorTimelinePanelWidth,
    this.editorTimelinePanelCollapsed = false,
  });

  final double master, bgm, sfx, autoDelay, typingMs;
  final bool lightTheme;
  final EditorPreviewRange editorPreviewRange;
  final EditorInheritedDragAction editorInheritedDragAction;
  final bool editorStageSnap;
  final bool editorExpandAdvanced;
  final bool editorExportEmbedPrts;

  /// 编排台故事板与可视化轨道的纵向高度比例（故事板占比，范围 0.18–0.82）。
  final double editorBoardTimelineRatio;

  /// 编排台右侧检视面板宽度（null 表示按窗口宽度自适应，拖拽后记录具体像素值）。
  final double? editorTimelinePanelWidth;

  /// 编排台右侧检视面板是否处于折叠状态。
  final bool editorTimelinePanelCollapsed;

  PlaybackSettings copyWith({
    double? master,
    double? bgm,
    double? sfx,
    double? autoDelay,
    double? typingMs,
    bool? lightTheme,
    EditorPreviewRange? editorPreviewRange,
    EditorInheritedDragAction? editorInheritedDragAction,
    bool? editorStageSnap,
    bool? editorExpandAdvanced,
    bool? editorExportEmbedPrts,
    double? editorBoardTimelineRatio,
    double? editorTimelinePanelWidth,
    bool clearEditorTimelinePanelWidth = false,
    bool? editorTimelinePanelCollapsed,
  }) => PlaybackSettings(
    master: master ?? this.master,
    bgm: bgm ?? this.bgm,
    sfx: sfx ?? this.sfx,
    autoDelay: autoDelay ?? this.autoDelay,
    typingMs: typingMs ?? this.typingMs,
    lightTheme: lightTheme ?? this.lightTheme,
    editorPreviewRange: editorPreviewRange ?? this.editorPreviewRange,
    editorInheritedDragAction:
        editorInheritedDragAction ?? this.editorInheritedDragAction,
    editorStageSnap: editorStageSnap ?? this.editorStageSnap,
    editorExpandAdvanced: editorExpandAdvanced ?? this.editorExpandAdvanced,
    editorExportEmbedPrts: editorExportEmbedPrts ?? this.editorExportEmbedPrts,
    editorBoardTimelineRatio:
        editorBoardTimelineRatio ?? this.editorBoardTimelineRatio,
    editorTimelinePanelWidth: clearEditorTimelinePanelWidth
        ? null
        : (editorTimelinePanelWidth ?? this.editorTimelinePanelWidth),
    editorTimelinePanelCollapsed:
        editorTimelinePanelCollapsed ?? this.editorTimelinePanelCollapsed,
  );

  Map<String, Object> toJson() => {
    'master': master,
    'bgm': bgm,
    'sfx': sfx,
    'autoDelay': autoDelay,
    'typingMs': typingMs,
    'lightTheme': lightTheme,
    'editorPreviewRange': editorPreviewRange.name,
    'editorInheritedDragAction': editorInheritedDragAction.name,
    'editorStageSnap': editorStageSnap,
    'editorExpandAdvanced': editorExpandAdvanced,
    'editorExportEmbedPrts': editorExportEmbedPrts,
    'editorBoardTimelineRatio': editorBoardTimelineRatio,
    'editorTimelinePanelWidth': ?editorTimelinePanelWidth,
    'editorTimelinePanelCollapsed': editorTimelinePanelCollapsed,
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
      editorBoardTimelineRatio: value('editorBoardTimelineRatio', 0.60, 0.18, 0.82),
      editorTimelinePanelWidth:
          optionalValue('editorTimelinePanelWidth', 280, 680),
      editorTimelinePanelCollapsed:
          json['editorTimelinePanelCollapsed'] == true,
    );
  }
}

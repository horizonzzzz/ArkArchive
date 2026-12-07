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
  });

  final double master, bgm, sfx, autoDelay, typingMs;
  final bool lightTheme;
  final EditorPreviewRange editorPreviewRange;
  final EditorInheritedDragAction editorInheritedDragAction;
  final bool editorStageSnap;
  final bool editorExpandAdvanced;
  final bool editorExportEmbedPrts;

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
  };

  factory PlaybackSettings.fromJson(Map<String, dynamic> json) {
    double value(String key, double fallback, double min, double max) {
      final n = json[key];
      return n is num && n.isFinite ? n.toDouble().clamp(min, max) : fallback;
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
    );
  }
}

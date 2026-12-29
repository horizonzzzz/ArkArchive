import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../../story_player/data/media_catalog.dart';
import '../../story_player/fx/fx_asset.dart';
import '../../story_player/runtime/story_engine.dart';
import '../../story_player/script.dart';
import '../../story_player/stage_state.dart';
import '../../story_player/ui/stage_frame_painter.dart';
import '../export_video/audio_timeline_recorder.dart';
import '../project/editor_project.dart';
import 'audio_feature_extractor.dart';
import '../../story_player/runtime/story_engine_observer.dart';

/// 试播档案的播放配置：用于区分「播放器实际观感」和「导出成片」。
enum PreviewProfile { playback, export }

/// 连续播放策略。
///
/// `rebuild` 用 `rebuildBefore` 快速定位；`continuous` 从脚本开头连续播放；
/// `auto` 在有负数采样偏移、跨镜衔接或起点之前的时间检查时自动选择连续播放。
enum PreviewContinuity { auto, rebuild, continuous }

enum PreviewStatus { completed, truncated, failed, cancelled }

enum PreviewVerdict { passed, partial, failed }

enum PreviewEvidenceKind {
  trace,
  frames,
  contactSheet,
  audioEvents,
  audioFeatures,
}

enum PreviewIssueSeverity { blocking, warning }

/// 试播报告的问题码。与方案第 5 节的硬条件一一对应。
abstract final class PreviewIssueCodes {
  static const timingMismatch = 'TIMING_MISMATCH';
  static const dialogueNotCleared = 'DIALOGUE_NOT_CLEARED';
  static const musicFadeMismatch = 'MUSIC_FADE_MISMATCH';
  static const routeUnreachable = 'ROUTE_UNREACHABLE';
  static const truncatedLimit = 'TRUNCATED_LIMIT';
  static const videoSkipped = 'VIDEO_SKIPPED';
  static const dialogueNotVerbatim = 'DIALOGUE_NOT_VERBATIM';
  static const durationOutOfRange = 'DURATION_OUT_OF_RANGE';
  static const audioNotStopped = 'AUDIO_NOT_STOPPED';
  static const cancelled = 'CANCELLED';
  static const startUnreachable = 'START_UNREACHABLE';
  static const compileFailed = 'COMPILE_FAILED';
  static const runFailed = 'RUN_FAILED';
  static const framesPendingReview = 'FRAMES_PENDING_REVIEW';
  static const frameLimit = 'FRAME_LIMIT';
  static const sampleOutOfRange = 'SAMPLE_OUT_OF_RANGE';
  static const subtitleOverlapsDialogue = 'SUBTITLE_OVERLAPS_DIALOGUE';
  static const speakerFocusMismatch = 'SPEAKER_FOCUS_MISMATCH';
  static const unsupportedCommand = 'UNSUPPORTED_COMMAND';
  static const playbackLoop = 'PLAYBACK_LOOP';
}

// ---------------------------------------------------------------------------
// 请求模型
// ---------------------------------------------------------------------------

class PreviewBeatRef {
  const PreviewBeatRef(this.sceneIndex, this.beatIndex);

  final int sceneIndex, beatIndex;
}

class PreviewRange {
  const PreviewRange({
    this.fromScene = 0,
    this.fromBeat = 0,
    this.toScene,
    this.toBeat,
    this.fromCommand,
    this.toCommand,
  });

  final int fromScene, fromBeat;
  final int? toScene, toBeat, fromCommand, toCommand;

  bool get isWholeStory =>
      fromScene == 0 &&
      fromBeat == 0 &&
      toScene == null &&
      toBeat == null &&
      fromCommand == null &&
      toCommand == null;

  Map<String, Object?> toJson() => {
    if (fromCommand != null) 'fromCommand': fromCommand,
    if (toCommand != null) 'toCommand': toCommand,
    if (fromCommand == null) 'fromScene': fromScene,
    if (fromCommand == null) 'fromBeat': fromBeat,
    if (toScene != null) 'toScene': toScene,
    if (toBeat != null) 'toBeat': toBeat,
  };
}

/// 分支路线：以指令索引或 `c<index>` 引用指定每个 `decision` 的选择值。
class PreviewRoute {
  const PreviewRoute({
    this.byCommandIndex = const {},
    this.byCommandRef = const {},
  });

  static const empty = PreviewRoute();

  final Map<int, String> byCommandIndex;
  final Map<String, String> byCommandRef;

  String? valueFor(int commandIndex) =>
      byCommandIndex[commandIndex] ?? byCommandRef['c$commandIndex'];

  Map<String, Object> toJson() => {
    'byCommandIndex': {
      for (final entry in byCommandIndex.entries) '${entry.key}': entry.value,
    },
    'byCommandRef': byCommandRef,
  };
}

class PreviewPlaybackSettings {
  const PreviewPlaybackSettings({
    this.doctorName = '博士',
    this.typingIntervalMs = 40,
    this.autoWaitSeconds = 0.6,
    this.volume = 0.8,
  });

  final String doctorName;
  final double typingIntervalMs;
  final double autoWaitSeconds;
  final double volume;

  Map<String, Object> toJson() => {
    'doctorName': doctorName,
    'typingIntervalMs': typingIntervalMs,
    'autoWaitSeconds': autoWaitSeconds,
    'volume': volume,
  };
}

class PreviewSample {
  const PreviewSample({
    this.commandIndex,
    this.commandRef,
    this.atMs,
    this.offsetMs = 0,
    this.label = '',
  }) : assert(
         commandIndex != null || commandRef != null || atMs != null,
         '采样点必须指定指令或绝对时间',
       );

  const PreviewSample.atCommand(int index, {double offset = 0, this.label = ''})
    : commandIndex = index,
      commandRef = null,
      atMs = null,
      offsetMs = offset;

  const PreviewSample.atRef(String ref, {double offset = 0, this.label = ''})
    : commandIndex = null,
      commandRef = ref,
      atMs = null,
      offsetMs = offset;

  const PreviewSample.atTime(double ms, {this.label = ''})
    : commandIndex = null,
      commandRef = null,
      atMs = ms,
      offsetMs = 0;

  final int? commandIndex;
  final String? commandRef;
  final double? atMs;
  final double offsetMs;
  final String label;

  int? get resolvedCommandIndex =>
      commandIndex ??
      (commandRef == null ? null : parsePreviewCommandRef(commandRef!));

  Map<String, Object?> toJson() => {
    if (commandIndex != null) 'commandIndex': commandIndex,
    if (commandRef != null) 'commandRef': commandRef,
    if (atMs != null) 'atMs': atMs,
    if (offsetMs != 0) 'offsetMs': offsetMs,
    if (label.isNotEmpty) 'label': label,
  };
}

class PreviewMusicFadeCheck {
  const PreviewMusicFadeCheck({
    this.commandIndex,
    this.commandRef,
    required this.targetMs,
    this.toleranceMs = 50,
  });

  final int? commandIndex;
  final String? commandRef;
  final double targetMs, toleranceMs;

  int? get resolvedCommandIndex =>
      commandIndex ??
      (commandRef == null ? null : parsePreviewCommandRef(commandRef!));

  Map<String, Object> toJson() => {
    'commandRef': commandRef ?? 'c${commandIndex ?? -1}',
    'targetMs': targetMs,
    'toleranceMs': toleranceMs,
  };
}

class PreviewDialogueClearedCheck {
  const PreviewDialogueClearedCheck({this.commandIndex, this.commandRef});

  final int? commandIndex;
  final String? commandRef;

  int? get resolvedCommandIndex =>
      commandIndex ??
      (commandRef == null ? null : parsePreviewCommandRef(commandRef!));

  Map<String, Object> toJson() => {
    'commandRef': commandRef ?? 'c${commandIndex ?? -1}',
  };
}

class PreviewStartGapCheck {
  const PreviewStartGapCheck({
    this.fromCommandIndex,
    this.fromCommandRef,
    this.toCommandIndex,
    this.toCommandRef,
    required this.targetMs,
    this.toleranceMs = 80,
  });

  final int? fromCommandIndex, toCommandIndex;
  final String? fromCommandRef, toCommandRef;
  final double targetMs, toleranceMs;

  int? get resolvedFrom =>
      fromCommandIndex ??
      (fromCommandRef == null ? null : parsePreviewCommandRef(fromCommandRef!));
  int? get resolvedTo =>
      toCommandIndex ??
      (toCommandRef == null ? null : parsePreviewCommandRef(toCommandRef!));

  Map<String, Object> toJson() => {
    'from': fromCommandRef ?? 'c${fromCommandIndex ?? -1}',
    'to': toCommandRef ?? 'c${toCommandIndex ?? -1}',
    'targetMs': targetMs,
    'toleranceMs': toleranceMs,
  };
}

class PreviewDurationRangeCheck {
  const PreviewDurationRangeCheck({this.minMs, this.maxMs});

  final double? minMs, maxMs;

  Map<String, Object> toJson() => {'minMs': ?minMs, 'maxMs': ?maxMs};
}

class PreviewChecks {
  const PreviewChecks({
    this.musicFadeMs = const [],
    this.dialogueCleared = const [],
    this.startGapMs = const [],
    this.durationRangeMs,
    this.verbatimDialogue = false,
    this.audioStopped = false,
  });

  final List<PreviewMusicFadeCheck> musicFadeMs;
  final List<PreviewDialogueClearedCheck> dialogueCleared;
  final List<PreviewStartGapCheck> startGapMs;
  final PreviewDurationRangeCheck? durationRangeMs;
  final bool verbatimDialogue, audioStopped;

  bool get isEmpty =>
      musicFadeMs.isEmpty &&
      dialogueCleared.isEmpty &&
      startGapMs.isEmpty &&
      durationRangeMs == null &&
      !verbatimDialogue &&
      !audioStopped;

  Map<String, Object?> toJson() => {
    if (musicFadeMs.isNotEmpty)
      'musicFadeMs': [for (final check in musicFadeMs) check.toJson()],
    if (dialogueCleared.isNotEmpty)
      'dialogueCleared': [for (final check in dialogueCleared) check.toJson()],
    if (startGapMs.isNotEmpty)
      'startGapMs': [for (final check in startGapMs) check.toJson()],
    if (durationRangeMs != null) 'durationRangeMs': durationRangeMs!.toJson(),
    if (verbatimDialogue) 'verbatimDialogue': true,
    if (audioStopped) 'audioStopped': true,
  };
}

class PreviewRequest {
  const PreviewRequest({
    required this.project,
    this.revision = 0,
    this.assetDigests = const {},
    this.range = const PreviewRange(),
    this.route = PreviewRoute.empty,
    this.profile = PreviewProfile.export,
    this.playback = const PreviewPlaybackSettings(),
    this.width = 1280,
    this.height = 720,
    this.fps = 30,
    this.samples = const [],
    this.sampleRouteEnd = false,
    this.evidence = const {
      PreviewEvidenceKind.trace,
      PreviewEvidenceKind.audioEvents,
    },
    this.checks = const PreviewChecks(),
    this.continuity = PreviewContinuity.auto,
    this.maxDurationMs = 300000,
    this.maxSteps = 20000,
    this.maxFrames = 12,
    this.audioWavBytes,
    this.audioIntroDurationMs,
    this.renderer,
    this.commandRefByIndex,
    this.beatRefByCoord,
    this.headerTitle = '',
    this.headerSubtitle = '',
  });

  final EditorProject project;
  final int revision;
  final Map<String, String> assetDigests;
  final PreviewRange range;
  final PreviewRoute route;
  final PreviewProfile profile;
  final PreviewPlaybackSettings playback;
  final int width, height;
  final double fps;
  final List<PreviewSample> samples;
  final bool sampleRouteEnd;
  final Set<PreviewEvidenceKind> evidence;
  final PreviewChecks checks;
  final PreviewContinuity continuity;
  final double maxDurationMs;
  final int maxSteps, maxFrames;

  /// 可选：已解码音频源（WAV）用于 `audioFeatures` 证据。
  final Uint8List? audioWavBytes;
  final double? audioIntroDurationMs;
  final PreviewFrameRenderer? renderer;

  /// 可选：命令索引到 RefTable 稳定引用的映射，优先用于报告字段。
  final Map<int, String>? commandRefByIndex;

  /// 可选：`'scene.beat'` 坐标到分镜稳定引用的映射。
  final Map<String, String>? beatRefByCoord;
  final String headerTitle, headerSubtitle;

  bool wants(PreviewEvidenceKind kind) => evidence.contains(kind);

  Map<String, Object?> toJson() => {
    'projectId': project.id,
    'projectTitle': project.title,
    'revision': revision,
    'assetDigests': assetDigests,
    'range': range.toJson(),
    'route': route.toJson(),
    'profile': profile.name,
    'playback': playback.toJson(),
    'width': width,
    'height': height,
    'fps': fps,
    'samples': [for (final sample in samples) sample.toJson()],
    'evidence': [for (final kind in evidence) kind.name],
    'checks': checks.toJson(),
    'continuity': continuity.name,
    'maxDurationMs': maxDurationMs,
    'maxSteps': maxSteps,
    'maxFrames': maxFrames,
  };
}

// ---------------------------------------------------------------------------
// 报告模型
// ---------------------------------------------------------------------------

class PreviewTimeRange {
  const PreviewTimeRange(this.startMs, this.endMs);

  final double startMs, endMs;

  double get durationMs => math.max(0, endMs - startMs);

  Map<String, Object> toJson() => {
    'startMs': _round(startMs),
    'endMs': _round(endMs),
  };
}

class PreviewVisibleObject {
  const PreviewVisibleObject({
    required this.kind,
    required this.key,
    required this.slot,
    required this.layer,
    this.alpha = 1,
  });

  final String kind;
  final String key;
  final String slot;
  final int layer;
  final double alpha;

  Map<String, Object> toJson() => {
    'kind': kind,
    'key': key,
    if (slot.isNotEmpty) 'slot': slot,
    'layer': layer,
    'alpha': _round(alpha),
  };
}

class PreviewFrame {
  PreviewFrame({
    required this.frameId,
    required this.requestedMs,
    required this.actualMs,
    required this.beatLabel,
    required this.beatRef,
    required this.commandRef,
    required this.visibleObjects,
    this.label = '',
    this.pngBytes,
    this.imageOmitted = false,
    this.width = 0,
    this.height = 0,
  });

  final String frameId;
  final double requestedMs, actualMs;
  final String beatLabel, beatRef, label;
  final String? commandRef;
  final List<PreviewVisibleObject> visibleObjects;
  final Uint8List? pngBytes;
  final bool imageOmitted;
  final int width, height;

  double get driftMs => actualMs - requestedMs;

  String get timecode => formatPreviewTimecode(actualMs);

  Map<String, Object?> toJson({bool includePng = false}) => {
    'frameId': frameId,
    'requestedMs': _round(requestedMs),
    'actualMs': _round(actualMs),
    'driftMs': _round(driftMs),
    'timecode': timecode,
    'beatRef': beatRef,
    'beatLabel': beatLabel,
    if (commandRef != null) 'commandRef': commandRef,
    if (label.isNotEmpty) 'label': label,
    'visibleObjects': [for (final object in visibleObjects) object.toJson()],
    'imageOmitted': imageOmitted,
    if (includePng && pngBytes != null) 'pngLength': pngBytes!.length,
    if (width > 0) 'width': width,
    if (height > 0) 'height': height,
  };
}

class PreviewCommandTrace {
  PreviewCommandTrace({
    required this.commandIndex,
    required this.tag,
    required this.sceneIndex,
    required this.beatIndex,
    required this.beatRef,
    required this.beatLabel,
    required this.startMs,
    required this.reentryCount,
    this.endMs,
    this.blocking = false,
    this.skippedReason,
    this.dialogueClearedBefore = true,
    this.dialogueVisibleAtEnd = false,
    this.dialogueText,
    this.commandRefOverride,
  });

  final int commandIndex;
  final String tag;
  final int sceneIndex, beatIndex;
  final String beatRef, beatLabel;
  final double startMs;
  final int reentryCount;
  double? endMs;
  bool blocking;
  String? skippedReason;
  bool dialogueClearedBefore;
  bool dialogueVisibleAtEnd;
  String? dialogueText;

  final String? commandRefOverride;

  String get commandRef => commandRefOverride ?? 'c$commandIndex';

  double get durationMs => math.max(0, (endMs ?? startMs) - startMs);

  Map<String, Object?> toJson() => {
    'commandIndex': commandIndex,
    'commandRef': commandRef,
    'tag': tag,
    'beatRef': beatRef,
    'beatLabel': beatLabel,
    'startMs': _round(startMs),
    if (endMs != null) 'endMs': _round(endMs!),
    'durationMs': _round(durationMs),
    'blocking': blocking,
    'reentryCount': reentryCount,
    if (skippedReason != null) 'skippedReason': skippedReason,
    'dialogueClearedBefore': dialogueClearedBefore,
    'dialogueVisibleAtEnd': dialogueVisibleAtEnd,
    if (dialogueText != null) 'dialogueText': dialogueText,
  };
}

class PreviewDialogueInterval {
  const PreviewDialogueInterval({
    required this.commandIndex,
    required this.commandRef,
    required this.speaker,
    required this.text,
    required this.startMs,
    this.endMs,
  });

  final int commandIndex;
  final String commandRef, speaker, text;
  final double startMs;
  final double? endMs;

  Map<String, Object?> toJson() => {
    'commandIndex': commandIndex,
    'commandRef': commandRef,
    'speaker': speaker,
    'text': text,
    'startMs': _round(startMs),
    if (endMs != null) 'endMs': _round(endMs!),
  };
}

class PreviewAudioEvent {
  const PreviewAudioEvent({
    required this.timeMs,
    required this.action,
    required this.channel,
    required this.isMusic,
    required this.loop,
    required this.delayMs,
    required this.fadeMs,
    required this.volume,
    this.keyUri,
    this.introUri,
    this.sourceKey = '',
    this.commandRef,
  });

  factory PreviewAudioEvent.fromRecorded(
    RecordedAudioEvent event, {
    String? commandRef,
  }) => PreviewAudioEvent(
    timeMs: event.timeSeconds * 1000.0,
    action: event.action.name,
    channel: event.channel,
    isMusic: event.isMusic,
    keyUri: event.keyUri?.toString(),
    introUri: event.introUri?.toString(),
    loop: event.loop,
    delayMs: event.delaySeconds * 1000.0,
    fadeMs: event.fadeSeconds * 1000.0,
    volume: event.volume,
    sourceKey: event.sourceKey,
    commandRef: commandRef,
  );

  final double timeMs;
  final String action, channel;
  final bool isMusic, loop;
  final double delayMs, fadeMs, volume;
  final String? keyUri, introUri;
  final String sourceKey;
  final String? commandRef;

  Map<String, Object?> toJson() => {
    'timeMs': _round(timeMs),
    'action': action,
    'channel': channel,
    'isMusic': isMusic,
    if (keyUri != null) 'keyUri': keyUri,
    if (introUri != null) 'introUri': introUri,
    'loop': loop,
    'delayMs': _round(delayMs),
    'fadeMs': _round(fadeMs),
    'volume': _round(volume),
    if (sourceKey.isNotEmpty) 'sourceKey': sourceKey,
    if (commandRef != null) 'commandRef': commandRef,
  };
}

class PreviewDecisionTrace {
  PreviewDecisionTrace({
    required this.commandIndex,
    required this.commandRef,
    required this.beatRef,
    required this.choices,
    required this.reachedAtMs,
    this.chosenValue,
    this.disabledValues = const [],
  });

  final int commandIndex;
  final String commandRef, beatRef;
  final List<String> choices;
  final List<String> disabledValues;
  final double reachedAtMs;
  String? chosenValue;

  Map<String, Object?> toJson() => {
    'commandIndex': commandIndex,
    'commandRef': commandRef,
    'beatRef': beatRef,
    'choices': choices,
    if (disabledValues.isNotEmpty) 'disabledValues': disabledValues,
    if (chosenValue != null) 'chosenValue': chosenValue,
    'reachedAtMs': _round(reachedAtMs),
  };
}

class PreviewUncoveredDecision {
  const PreviewUncoveredDecision({
    required this.commandIndex,
    required this.commandRef,
    required this.beatRef,
    required this.reached,
    required this.uncoveredValues,
  });

  final int commandIndex;
  final String commandRef, beatRef;
  final bool reached;
  final List<String> uncoveredValues;

  Map<String, Object> toJson() => {
    'commandIndex': commandIndex,
    'commandRef': commandRef,
    'beatRef': beatRef,
    'reached': reached,
    'uncoveredValues': uncoveredValues,
  };
}

class PreviewCheckResult {
  const PreviewCheckResult({
    required this.kind,
    required this.passed,
    this.commandRef,
    this.targetMs,
    this.measuredMs,
    this.detail = '',
  });

  final String kind;
  final bool passed;
  final String? commandRef;
  final double? targetMs, measuredMs;
  final String detail;

  Map<String, Object?> toJson() => {
    'kind': kind,
    'passed': passed,
    if (commandRef != null) 'commandRef': commandRef,
    if (targetMs != null) 'targetMs': _round(targetMs!),
    if (measuredMs != null) 'measuredMs': _round(measuredMs!),
    if (detail.isNotEmpty) 'detail': detail,
  };
}

class PreviewIssue {
  const PreviewIssue({
    required this.code,
    required this.message,
    this.severity = PreviewIssueSeverity.blocking,
    this.commandRef,
    this.beatRef,
    this.expectedMs,
    this.observedMs,
    this.evidence = const [],
    this.lastCommandRef,
    this.occurrences = 1,
  });

  final String code, message;
  final PreviewIssueSeverity severity;
  final String? commandRef, beatRef;
  final double? expectedMs, observedMs;
  final List<String> evidence;
  final String? lastCommandRef;
  final int occurrences;

  bool get isBlocking => severity == PreviewIssueSeverity.blocking;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    'severity': severity.name,
    if (commandRef != null) 'commandRef': commandRef,
    if (beatRef != null) 'beatRef': beatRef,
    if (expectedMs != null) 'expectedMs': _round(expectedMs!),
    if (observedMs != null) 'observedMs': _round(observedMs!),
    if (evidence.isNotEmpty) 'evidence': evidence,
    if (lastCommandRef != null) 'lastCommandRef': lastCommandRef,
    if (occurrences > 1) 'occurrences': occurrences,
  };
}

/// 同一路线上连续经过一个分镜的舞台状态与停点。
class PreviewBeatSummary {
  PreviewBeatSummary(
    this.beatRef,
    this.label,
    this.startMs,
    this.firstCommandRef,
    this.entryState,
  ) : endMs = startMs,
      lastCommandRef = firstCommandRef,
      exitState = entryState;

  final String beatRef, label, firstCommandRef;
  final double startMs;
  double endMs, fixedDelayMs = 0;
  String lastCommandRef;
  final Map<String, Object?> entryState;
  Map<String, Object?> exitState;
  int dialogueCount = 0, narrationCount = 0, subtitleStops = 0;
  final Set<String> speakers = {};
  final List<String> textRefs = [];

  Map<String, Object?> toJson() => {
    'beatRef': beatRef,
    'label': label,
    'startMs': _round(startMs),
    'endMs': _round(endMs),
    'firstCommandRef': firstCommandRef,
    'lastCommandRef': lastCommandRef,
    'entryState': entryState,
    if (exitState != entryState) 'exitState': exitState,
    'fixedDelayMs': _round(fixedDelayMs),
    'dialogueCount': dialogueCount,
    'narrationCount': narrationCount,
    'subtitleStops': subtitleStops,
    'speakers': speakers.take(8).toList(),
    'textRefs': textRefs,
  };
}

class PreviewReport {
  PreviewReport({
    required this.reportId,
    required this.createdAtMs,
    required this.request,
    required this.status,
    required this.verdict,
    required this.continuityMode,
    required this.totalDurationMs,
    required this.rangeStartCommand,
    required this.rangeEndCommand,
    required this.trace,
    required this.frames,
    required this.omittedStaticRanges,
    required this.dialogueIntervals,
    required this.audioEvents,
    required this.audioFeatures,
    required this.coveredBeats,
    required this.coveredDecisions,
    required this.uncoveredDecisions,
    required this.skippedVideoCommands,
    required this.conditions,
    required this.issues,
    required this.warnings,
    required this.sentFrameIds,
    required this.reviewedFrameIds,
    required this.contactSheetPng,
    required this.contactSheetFrameIds,
    required this.partialVerification,
    this.framesRenderedWithAssets = true,
    this.fixedDelayMs = 0,
    this.estimatedReadingSeconds = 0,
    this.beatSummaries = const [],
  });

  final String reportId;
  final int createdAtMs;
  final PreviewRequest request;
  final PreviewStatus status;
  PreviewVerdict verdict;
  final String continuityMode;
  final double totalDurationMs;
  final double fixedDelayMs;
  final double estimatedReadingSeconds;
  final List<PreviewBeatSummary> beatSummaries;
  final int rangeStartCommand, rangeEndCommand;
  final List<PreviewCommandTrace> trace;
  final List<PreviewFrame> frames;
  final List<PreviewTimeRange> omittedStaticRanges;
  final List<PreviewDialogueInterval> dialogueIntervals;
  final List<PreviewAudioEvent> audioEvents;
  final AudioAcousticFeatures? audioFeatures;
  final Set<String> coveredBeats;
  final List<PreviewDecisionTrace> coveredDecisions;
  final List<PreviewUncoveredDecision> uncoveredDecisions;
  final List<String> skippedVideoCommands;
  final List<PreviewCheckResult> conditions;
  final List<PreviewIssue> issues;
  final List<String> warnings;
  final Set<String> sentFrameIds;
  final Set<String> reviewedFrameIds;
  final Uint8List? contactSheetPng;
  final List<String> contactSheetFrameIds;
  final bool partialVerification;

  /// 记录试播终点时的背景音乐事件状态，无需读取或混音实际音频。
  Map<String, Object?> get musicAtEnd {
    final channels = <String, Map<String, Object?>>{};
    for (final event in audioEvents.where((event) => event.isMusic)) {
      if (event.action == 'play') {
        channels[event.channel] = {
          'state': event.timeMs + event.delayMs > totalDurationMs
              ? 'scheduled'
              : 'playing',
          'key': event.sourceKey,
          'commandRef': event.commandRef,
        };
      } else if (event.action == 'stop') {
        if (channels.containsKey(event.channel) &&
            event.timeMs + event.fadeMs > totalDurationMs) {
          channels[event.channel] = {
            ...channels[event.channel]!,
            'state': 'fading',
            'commandRef': event.commandRef,
            'remainingFadeMs': _round(
              event.timeMs + event.fadeMs - totalDurationMs,
            ),
          };
        } else {
          channels.remove(event.channel);
        }
      }
    }
    return channels;
  }

  /// 画面是否在具备可见纹理的渲染器上生成；false 表示跳过了无纹理全黑帧。
  final bool framesRenderedWithAssets;

  /// 画面证据已产出但尚未经人工/视觉复核，或请求了画面却没有可用画面。
  bool get framesPendingReview {
    final wanted =
        request.wants(PreviewEvidenceKind.frames) ||
        request.wants(PreviewEvidenceKind.contactSheet);
    if (!wanted) return false;
    if (sentFrameIds.isEmpty) return true;
    return sentFrameIds.any((id) => !reviewedFrameIds.contains(id));
  }

  /// 项目修订或素材摘要变化后由服务调用方标记；过期报告保留原始证据。
  bool stale = false;

  int get revision => request.revision;

  Map<String, String> get assetDigests => request.assetDigests;

  PreviewProfile get profile => request.profile;

  List<PreviewIssue> get blockingIssues =>
      issues.where((issue) => issue.isBlocking).toList(growable: false);

  /// 列出试播未完整运行而没有执行的显式检查。
  Map<String, Object?> get uncheckedConditions =>
      status == PreviewStatus.completed ? const {} : request.checks.toJson();

  /// 标记过期；过期报告不再允许维持 passed 结论。
  void markStale() {
    stale = true;
    if (verdict == PreviewVerdict.passed) verdict = PreviewVerdict.partial;
  }

  void markFramesReviewed(Iterable<String> frameIds) {
    for (final id in frameIds) {
      if (sentFrameIds.contains(id)) reviewedFrameIds.add(id);
    }
  }

  Map<String, Object?> toJson({bool includePng = false}) => {
    'reportId': reportId,
    'createdAtMs': createdAtMs,
    'revision': revision,
    'assetDigests': assetDigests,
    'profile': profile.name,
    'stale': stale,
    'status': status.name,
    'verdict': verdict.name,
    'continuityMode': continuityMode,
    'totalDurationMs': _round(totalDurationMs),
    'autoSweepMs': _round(totalDurationMs),
    'fixedDelayMs': _round(fixedDelayMs),
    'estimatedReadingSeconds': _round(estimatedReadingSeconds),
    'rangeStartCommand': rangeStartCommand,
    'rangeEndCommand': rangeEndCommand,
    'range': request.range.toJson(),
    'route': request.route.toJson(),
    'conditions': [for (final condition in conditions) condition.toJson()],
    if (uncheckedConditions.isNotEmpty)
      'uncheckedConditions': uncheckedConditions,
    'coveredBeats': coveredBeats.toList(),
    'beatSummaries': [for (final beat in beatSummaries) beat.toJson()],
    'coveredDecisions': [
      for (final decision in coveredDecisions) decision.toJson(),
    ],
    'uncoveredDecisions': [
      for (final decision in uncoveredDecisions) decision.toJson(),
    ],
    'skippedVideoCommands': skippedVideoCommands,
    'partialVerification': partialVerification,
    'framesRenderedWithAssets': framesRenderedWithAssets,
    'framesPendingReview': framesPendingReview,
    'sentFrameIds': sentFrameIds.toList(),
    'reviewedFrameIds': reviewedFrameIds.toList(),
    'trace': [for (final entry in trace) entry.toJson()],
    'dialogueIntervals': [
      for (final interval in dialogueIntervals) interval.toJson(),
    ],
    'audioEvents': [for (final event in audioEvents) event.toJson()],
    'musicAtEnd': musicAtEnd,
    if (audioFeatures != null) 'audioFeatures': audioFeatures!.toJson(),
    'frames': [
      for (final frame in frames) frame.toJson(includePng: includePng),
    ],
    'omittedStaticRanges': [
      for (final range in omittedStaticRanges) range.toJson(),
    ],
    if (contactSheetPng != null) 'contactSheetLength': contactSheetPng!.length,
    'contactSheetFrameIds': contactSheetFrameIds,
    'issues': [for (final issue in issues) issue.toJson()],
    'warnings': warnings,
    'request': request.toJson(),
  };
}

class PreviewEvidenceSlice {
  const PreviewEvidenceSlice({
    required this.reportId,
    required this.stale,
    required this.fromMs,
    required this.toMs,
    required this.trace,
    required this.frames,
    required this.audioEvents,
    this.beatSummaries = const [],
  });

  final String reportId;
  final bool stale;
  final double? fromMs, toMs;
  final List<PreviewCommandTrace> trace;
  final List<PreviewFrame> frames;
  final List<PreviewAudioEvent> audioEvents;
  final List<PreviewBeatSummary> beatSummaries;

  Map<String, Object?> toJson({bool includePng = false}) => {
    'reportId': reportId,
    'stale': stale,
    if (fromMs != null) 'fromMs': _round(fromMs!),
    if (toMs != null) 'toMs': _round(toMs!),
    'trace': [for (final entry in trace) entry.toJson()],
    'frames': [
      for (final frame in frames) frame.toJson(includePng: includePng),
    ],
    'audioEvents': [for (final event in audioEvents) event.toJson()],
    'beatSummaries': [for (final beat in beatSummaries) beat.toJson()],
  };
}

// ---------------------------------------------------------------------------
// 离屏渲染接口
// ---------------------------------------------------------------------------

class PreviewRenderRequest {
  const PreviewRenderRequest({
    required this.state,
    required this.width,
    required this.height,
    required this.layout,
    this.showDialogue = true,
    this.isTyping = false,
    this.highlightedChoiceValue,
    this.headerTitle = '',
    this.headerSubtitle = '',
    this.showFanmadeNotice = false,
    this.fadeOutAlpha = 0,
  });

  final StageState state;
  final int width, height;
  final VideoCanvasLayout layout;
  final bool showDialogue, isTyping, showFanmadeNotice;
  final String? highlightedChoiceValue;
  final String headerTitle, headerSubtitle;
  final double fadeOutAlpha;
}

/// 离屏帧渲染器：默认实现 [StagePreviewFrameRenderer]，测试可注入替身或传 null 关闭画面。
abstract class PreviewFrameRenderer {
  Future<Uint8List?> renderFrame(PreviewRenderRequest request);

  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  });
}

/// 单次试播前准备好的真实渲染上下文（目录、特效资源、纹理渲染器与回收回调）。
class PreviewPreparedStage {
  const PreviewPreparedStage({
    required this.renderer,
    this.catalog,
    this.effectAssets = const {},
    this.characterArtSize,
    this.imageNaturalWidth,
    this.warnings = const [],
    this.onDispose,
  });

  final PreviewFrameRenderer renderer;
  final MediaCatalog? catalog;
  final Map<String, FxAsset> effectAssets;
  final Offset? Function(String key)? characterArtSize;
  final double? Function(String key)? imageNaturalWidth;
  final List<String> warnings;
  final VoidCallback? onDispose;
}

/// 在请求需要画面证据且未显式指定渲染器时，按当前作品按需准备纹理渲染上下文。
typedef PreviewStagePreparer = Future<PreviewPreparedStage?> Function(
  PreviewRequest request,
  PreviewCancellationToken token,
);

/// 渲染器是否具备可见纹理；自定义替身默认视为有画面，Stage 渲染器按纹理判断。
extension PreviewFrameRendererVisualAssets on PreviewFrameRenderer {
  bool get hasVisualAssets => switch (this) {
    StagePreviewFrameRenderer(:final hasVisualAssets) => hasVisualAssets,
    _ => true,
  };
}

/// 使用 [StageFramePainter.renderFrameRgba] 渲染并编码 PNG。
class StagePreviewFrameRenderer implements PreviewFrameRenderer {
  StagePreviewFrameRenderer({
    required this.painter,
    this.layout = VideoCanvasLayout.landscape16x9,
    this.showDialogue = true,
    this.showFanmadeNotice = false,
    bool? hasVisualAssets,
  }) : hasVisualAssets = hasVisualAssets ?? painter.textures.isNotEmpty;

  /// 无外置纹理时的默认离屏渲染器，可直接绘制舞台、对白、贴纸与选项。
  factory StagePreviewFrameRenderer.basic({
    MediaCatalog? catalog,
    Map<Uri, ui.Image> textures = const {},
    VideoCanvasLayout layout = VideoCanvasLayout.landscape16x9,
    bool showDialogue = true,
    bool showFanmadeNotice = false,
  }) => StagePreviewFrameRenderer(
    painter: StageFramePainter(
      catalog:
          catalog ??
          MediaCatalog(
            variables: const {},
            characters: const {},
            backgroundPpu: const {},
          ),
      textures: textures,
    ),
    layout: layout,
    showDialogue: showDialogue,
    showFanmadeNotice: showFanmadeNotice,
  );

  final StageFramePainter painter;
  final bool hasVisualAssets;
  final VideoCanvasLayout layout;
  final bool showDialogue, showFanmadeNotice;

  @override
  Future<Uint8List?> renderFrame(PreviewRenderRequest request) async {
    final rgba = await painter.renderFrameRgba(
      state: request.state,
      width: request.width,
      height: request.height,
      layout: request.layout,
      showDialogue: request.showDialogue && showDialogue,
      isTyping: request.isTyping,
      highlightedChoiceValue: request.highlightedChoiceValue,
      headerTitle: request.headerTitle,
      headerSubtitle: request.headerSubtitle,
      showFanmadeNotice: request.showFanmadeNotice || showFanmadeNotice,
      fadeOutAlpha: request.fadeOutAlpha,
    );
    return _encodeRgbaPng(rgba, request.width, request.height);
  }

  @override
  Future<Uint8List?> composeContactSheet({
    required List<PreviewFrame> frames,
    required int width,
    required int height,
  }) => _composeContactSheet(frames: frames, width: width, height: height);
}

// ---------------------------------------------------------------------------
// 取消令牌
// ---------------------------------------------------------------------------

class PreviewCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

/// 试播任务被取消或超限时返回的状态事件。
class _FrameTarget {
  _FrameTarget({
    required this.label,
    this.commandIndex,
    this.offsetMs = 0,
    this.atMs,
  });

  final String label;
  final int? commandIndex;
  final double offsetMs;
  final double? atMs;
}

class _DialogueRecord {
  const _DialogueRecord({
    required this.commandIndex,
    required this.speaker,
    required this.text,
    required this.timeMs,
  });

  final int commandIndex;
  final String speaker, text;
  final double timeMs;
}

// ---------------------------------------------------------------------------
// 服务
// ---------------------------------------------------------------------------

class StoryPreviewService {
  StoryPreviewService({
    this.renderer,
    this.stagePreparer,
    MediaCatalog? catalog,
    this.characterNameResolver,
    this.audioFeatureExtractor = const AudioFeatureExtractor(),
    this.maxContactSheetTiles = 6,
    DateTime Function()? clock,
  }) : catalog =
           catalog ??
           MediaCatalog(
             variables: const {},
             characters: const {},
             backgroundPpu: const {},
           ),
       _clock = clock ?? DateTime.now;

  final PreviewFrameRenderer? renderer;
  final PreviewStagePreparer? stagePreparer;
  final MediaCatalog catalog;
  final String? Function(String key)? characterNameResolver;
  final AudioFeatureExtractor audioFeatureExtractor;
  final int maxContactSheetTiles;
  final DateTime Function() _clock;

  final Map<String, PreviewReport> _reports = {};
  PreviewReport? _latest;
  bool _busy = false;
  PreviewCancellationToken? _activeToken;
  int _reportCounter = 0;

  bool get isBusy => _busy;

  PreviewReport? get latestReport => _latest;

  PreviewReport? report(String reportId) => _reports[reportId];

  /// 取消当前运行中的试播；取消是协作式的，步进循环下一次检查即退出。
  void cancelActive() => _activeToken?.cancel();

  Future<PreviewReport> run(
    PreviewRequest request, {
    PreviewCancellationToken? cancelToken,
  }) async {
    if (_busy) {
      throw StateError('同一时间只能运行一个试播任务');
    }
    _busy = true;
    final token = cancelToken ?? PreviewCancellationToken();
    _activeToken = token;
    try {
      final report = await _run(request, token);
      _reports[report.reportId] = report;
      _latest = report;
      return report;
    } finally {
      _busy = false;
      _activeToken = null;
    }
  }

  void markReportStale(String reportId) => _reports[reportId]?.markStale();

  /// 按时间区间、帧号或指令引用读取报告局部证据；过期报告照常返回并标记 stale。
  PreviewEvidenceSlice evidenceRead(
    String reportId, {
    double? fromMs,
    double? toMs,
    String? frameId,
    int? commandIndex,
    String? commandRef,
    String? beatRef,
    bool includePng = false,
  }) {
    final report = _reports[reportId];
    if (report == null) {
      throw StateError('未找到试播报告 $reportId');
    }
    final refMap = report.request.commandRefByIndex;
    int? index = commandIndex;
    String? expectedRef;
    if (index == null && commandRef != null && commandRef.trim().isNotEmpty) {
      final normalized = commandRef.trim().toLowerCase();
      if (refMap != null && refMap.isNotEmpty) {
        for (final entry in refMap.entries) {
          if (entry.value.trim().toLowerCase() == normalized) {
            index = entry.key;
            expectedRef = entry.value;
            break;
          }
        }
        if (index == null) {
          // 已提供稳定引用映射时，未命中不得再按数字截成扁平下标误配其他指令。
          return PreviewEvidenceSlice(
            reportId: reportId,
            stale: report.stale,
            fromMs: fromMs,
            toMs: toMs,
            trace: const [],
            frames: const [],
            audioEvents: const [],
          );
        }
      } else {
        index = parsePreviewCommandRef(commandRef);
      }
    }
    expectedRef ??= index == null ? null : (refMap?[index] ?? 'c$index');
    bool inTime(double start, double end) {
      if (fromMs != null && end < fromMs) return false;
      if (toMs != null && start > toMs) return false;
      return true;
    }

    final trace = report.trace
        .where((entry) {
          if (beatRef != null && entry.beatRef != beatRef) return false;
          if (index != null && entry.commandIndex != index) return false;
          return inTime(entry.startMs, entry.endMs ?? entry.startMs);
        })
        .toList(growable: false);
    final frames = report.frames
        .where((frame) {
          if (beatRef != null && frame.beatRef != beatRef) return false;
          if (frameId != null && frame.frameId != frameId) return false;
          if (index != null &&
              frame.commandRef != expectedRef &&
              frame.commandRef != 'c$index') {
            return false;
          }
          return inTime(frame.actualMs, frame.actualMs);
        })
        .toList(growable: false);
    final beats = report.beatSummaries
        .where((beat) {
          if (beatRef != null && beat.beatRef != beatRef) return false;
          if (index != null &&
              !trace.any(
                (entry) =>
                    entry.beatRef == beat.beatRef &&
                    entry.startMs >= beat.startMs &&
                    entry.startMs <= beat.endMs,
              )) {
            return false;
          }
          return inTime(beat.startMs, beat.endMs);
        })
        .toList(growable: false);
    final audioEvents = report.audioEvents
        .where((event) {
          if (beatRef != null &&
              !beats.any(
                (beat) =>
                    beat.startMs <= event.timeMs && event.timeMs <= beat.endMs,
              )) {
            return false;
          }
          if (index != null &&
              event.commandRef != expectedRef &&
              event.commandRef != 'c$index') {
            return false;
          }
          return inTime(event.timeMs, event.timeMs);
        })
        .toList(growable: false);
    return PreviewEvidenceSlice(
      reportId: reportId,
      stale: report.stale,
      fromMs: fromMs,
      toMs: toMs,
      trace: trace,
      frames: frames,
      audioEvents: audioEvents,
      beatSummaries: beats,
    );
  }

  Future<PreviewReport> _run(
    PreviewRequest request,
    PreviewCancellationToken token,
  ) async {
    final reportId = 'r${++_reportCounter}';
    final createdAt = _clock().millisecondsSinceEpoch;
    final issues = <PreviewIssue>[];
    final warnings = <String>[];
    final trace = <PreviewCommandTrace>[];
    final frames = <PreviewFrame>[];
    final dialogue = <_DialogueRecord>[];
    final decisions = <PreviewDecisionTrace>[];
    final videoHits = <String>[];
    final omittedRanges = <PreviewTimeRange>[];
    final coveredBeats = <String>{};
    final pendingSamples = <_FrameTarget>[];
    final atSamples = <_FrameTarget>[];

    final CompiledProject compiled;
    try {
      compiled = request.project.compile();
    } on FormatException catch (error) {
      return _failedReport(
        reportId: reportId,
        createdAt: createdAt,
        request: request,
        status: PreviewStatus.failed,
        issues: [
          PreviewIssue(
            code: PreviewIssueCodes.compileFailed,
            message: '项目编译失败：${error.message}',
          ),
        ],
        warnings: warnings,
        trace: trace,
        frames: frames,
        omittedRanges: omittedRanges,
        dialogue: dialogue,
        audioEvents: const [],
        conditions: const [],
        coveredBeats: coveredBeats,
        decisions: decisions,
        uncovered: const [],
        skippedVideo: videoHits,
        rangeStart: 0,
        rangeEnd: 0,
        totalDurationMs: 0,
        continuityMode: 'rebuild',
        audioFeatures: null,
      );
    }

    PreviewPreparedStage? prepared;
    final wantsVisual =
        request.wants(PreviewEvidenceKind.frames) ||
        request.wants(PreviewEvidenceKind.contactSheet);
    if (wantsVisual && request.renderer == null && stagePreparer != null) {
      try {
        prepared = await stagePreparer!(request, token);
      } catch (error) {
        warnings.add('离屏纹理准备失败，已降级为无纹理模式：$error');
      }
    }
    try {
      return await _runWithPrepared(
        request: request,
        token: token,
        reportId: reportId,
        createdAt: createdAt,
        compiled: compiled,
        prepared: prepared,
        issues: issues,
        warnings: warnings,
        trace: trace,
        frames: frames,
        dialogue: dialogue,
        decisions: decisions,
        videoHits: videoHits,
        omittedRanges: omittedRanges,
        coveredBeats: coveredBeats,
        pendingSamples: pendingSamples,
        atSamples: atSamples,
      );
    } finally {
      prepared?.onDispose?.call();
    }
  }

  Future<PreviewReport> _runWithPrepared({
    required PreviewRequest request,
    required PreviewCancellationToken token,
    required String reportId,
    required int createdAt,
    required CompiledProject compiled,
    required PreviewPreparedStage? prepared,
    required List<PreviewIssue> issues,
    required List<String> warnings,
    required List<PreviewCommandTrace> trace,
    required List<PreviewFrame> frames,
    required List<_DialogueRecord> dialogue,
    required List<PreviewDecisionTrace> decisions,
    required List<String> videoHits,
    required List<PreviewTimeRange> omittedRanges,
    required Set<String> coveredBeats,
    required List<_FrameTarget> pendingSamples,
    required List<_FrameTarget> atSamples,
  }) async {
    if (prepared != null) {
      for (final warning in prepared.warnings) {
        if (!warnings.contains(warning)) warnings.add(warning);
      }
    }
    final effectiveCatalog = prepared?.catalog ?? catalog;

    final commands = compiled.script.commands;
    final beatByCommand = <int, (int, int)>{};
    final beatLabelByRef = <String, String>{};
    final ranges = compiled.ranges;
    for (final entry in ranges.entries) {
      final (sceneIndex, beatIndex) = entry.key;
      final scene = request.project.scenes[sceneIndex];
      final beat = scene.beats[beatIndex];
      final ref = 'b$sceneIndex.$beatIndex';
      beatLabelByRef[ref] = '${scene.title} / ${beat.title}';
      for (var i = entry.value.$1; i < entry.value.$2; i++) {
        beatByCommand[i] = (sceneIndex, beatIndex);
      }
    }

    String commandRefFor(int index) =>
        request.commandRefByIndex?[index] ?? 'c$index';
    String beatRefFor(int sceneIndex, int beatIndex) =>
        request.beatRefByCoord?['$sceneIndex.$beatIndex'] ??
        'b$sceneIndex.$beatIndex';
    String beatLabelFor(int sceneIndex, int beatIndex) =>
        beatLabelByRef['b$sceneIndex.$beatIndex'] ?? request.project.title;

    final int startCommand;
    final int endCommand;
    try {
      startCommand = _resolveStart(request, compiled);
      endCommand = _resolveEnd(request, compiled);
    } on FormatException catch (error) {
      issues.add(
        PreviewIssue(
          code: PreviewIssueCodes.startUnreachable,
          message: error.message,
        ),
      );
      return _failedReport(
        reportId: reportId,
        createdAt: createdAt,
        request: request,
        status: PreviewStatus.failed,
        issues: issues,
        warnings: warnings,
        trace: trace,
        frames: frames,
        omittedRanges: omittedRanges,
        dialogue: dialogue,
        audioEvents: const [],
        conditions: const [],
        coveredBeats: coveredBeats,
        decisions: decisions,
        uncovered: const [],
        skippedVideo: videoHits,
        rangeStart: 0,
        rangeEnd: 0,
        totalDurationMs: 0,
        continuityMode: 'rebuild',
        audioFeatures: null,
      );
    }
    if (startCommand >= endCommand || commands.isEmpty) {
      issues.add(
        const PreviewIssue(
          code: PreviewIssueCodes.startUnreachable,
          message: '试播范围为空',
        ),
      );
      return _failedReport(
        reportId: reportId,
        createdAt: createdAt,
        request: request,
        status: PreviewStatus.failed,
        issues: issues,
        warnings: warnings,
        trace: trace,
        frames: frames,
        omittedRanges: omittedRanges,
        dialogue: dialogue,
        audioEvents: const [],
        conditions: const [],
        coveredBeats: coveredBeats,
        decisions: decisions,
        uncovered: const [],
        skippedVideo: videoHits,
        rangeStart: startCommand,
        rangeEnd: endCommand,
        totalDurationMs: 0,
        continuityMode: 'rebuild',
        audioFeatures: null,
      );
    }

    final explicitCommandSamples = request.samples
        .where((sample) => sample.atMs == null)
        .toList(growable: false);
    final hasNegativeOffset = explicitCommandSamples.any(
      (sample) => sample.offsetMs < 0,
    );
    final checksBeforeStart = request.checks.startGapMs.any(
      (check) =>
          (check.resolvedFrom ?? startCommand) < startCommand ||
          (check.resolvedTo ?? startCommand) < startCommand,
    );
    final wantsContinuous = switch (request.continuity) {
      PreviewContinuity.continuous => true,
      PreviewContinuity.rebuild => startCommand == 0,
      PreviewContinuity.auto =>
        startCommand == 0 || hasNegativeOffset || checksBeforeStart,
    };
    final executionStart = wantsContinuous ? 0 : startCommand;
    final continuityMode = wantsContinuous ? 'continuous' : 'rebuild';

    for (final sample in request.samples) {
      final index = sample.resolvedCommandIndex;
      if (index == null) {
        atSamples.add(_FrameTarget(label: sample.label, atMs: sample.atMs));
        continue;
      }
      if (index < executionStart || index >= endCommand) {
        final ref = commandRefFor(index);
        warnings.add('采样点 $ref 不在执行范围内，已忽略');
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.sampleOutOfRange,
            message: '采样点 $ref 不在执行范围内',
            severity: PreviewIssueSeverity.warning,
            commandRef: ref,
          ),
        );
        continue;
      }
      pendingSamples.add(
        _FrameTarget(
          label: sample.label.isEmpty ? '指定采样' : sample.label,
          commandIndex: index,
          offsetMs: sample.offsetMs,
        ),
      );
    }
    atSamples.sort((a, b) => (a.atMs ?? 0).compareTo(b.atMs ?? 0));

    late StoryEngine engine;
    final beatSummaries = <PreviewBeatSummary>[];
    PreviewBeatSummary? activeBeat;
    int? currentSubtitle;
    int? overlapSubtitle;
    PreviewIssue? lastOverlap;
    PreviewIssue? lastFocus;
    final stageRenderer =
        request.renderer ?? prepared?.renderer ?? this.renderer;
    final fontFamily = stageRenderer is StagePreviewFrameRenderer
        ? stageRenderer.painter.fontFamily
        : StageBundleResources.defaultFontFamily;

    void addPerformanceIssue(PreviewIssue issue, PreviewIssue? previous) {
      if (previous != null) {
        issues[issues.indexOf(previous)] = issue;
      } else {
        issues.add(issue);
      }
    }

    void checkSubtitle(int index, double timeMs) {
      final subtitleIndex = currentSubtitle;
      if (subtitleIndex == null ||
          !StageFramePainter.subtitleIntersectsDialogue(
            engine.state,
            fontFamily: fontFamily,
          )) {
        overlapSubtitle = null;
        lastOverlap = null;
        return;
      }
      final beat = activeBeat?.beatRef;
      final previous =
          overlapSubtitle == subtitleIndex && lastOverlap?.beatRef == beat
          ? lastOverlap
          : null;
      final issue = PreviewIssue(
        code: PreviewIssueCodes.subtitleOverlapsDialogue,
        message: '字幕与对白正文的排版区域相交，请核对同时显示时的可读性。',
        severity: PreviewIssueSeverity.warning,
        commandRef: previous?.commandRef ?? commandRefFor(index),
        beatRef: beat,
        observedMs: previous?.observedMs ?? timeMs,
        evidence: ['subtitle=${commandRefFor(subtitleIndex)}'],
        lastCommandRef: previous == null ? null : commandRefFor(index),
        occurrences: (previous?.occurrences ?? 0) + 1,
      );
      addPerformanceIssue(issue, previous);
      lastOverlap = issue;
      overlapSubtitle = subtitleIndex;
    }

    final activeEntries = <int, PreviewCommandTrace>{};
    final unsupportedRefs = <int>{};
    // 试播实时熔断：无阻塞回跳不能等到 maxSteps 才停止，否则 trace 与内存会先膨胀。
    const maxTraceEntries = 20000;
    const maxWarpReentriesWithoutDecision = 8;
    final warpReentriesSinceDecision = <int, int>{};
    var warpLoopDetected = false;
    var traceLimitReached = false;
    var stopRecordingAfterLimit = false;
    final audioRecorder = AudioTimelineRecorder(
      catalog: effectiveCatalog,
      nowSeconds: () => engine.playbackMicros / 1000000.0,
      onWarning: (message) {
        if (!warnings.contains(message)) warnings.add(message);
      },
    );
    final observer = _RecordingObserver(
      onStart: (index, command, timeMs) {
        if (command.tag == 'decision') {
          warpReentriesSinceDecision.clear();
        }
        final recording = !stopRecordingAfterLimit;
        PreviewCommandTrace? entry;
        final beat = beatByCommand[index] ?? (0, 0);
        final beatRef = beatRefFor(beat.$1, beat.$2);
        if (recording) {
          entry = PreviewCommandTrace(
            commandIndex: index,
            commandRefOverride: commandRefFor(index),
            tag: command.tag,
            sceneIndex: beat.$1,
            beatIndex: beat.$2,
            beatRef: beatRef,
            beatLabel: beatLabelFor(beat.$1, beat.$2),
            startMs: timeMs,
            reentryCount: (activeEntries[index]?.reentryCount ?? 0) + 1,
            dialogueClearedBefore: !engine.state.dialogueVisible,
          );
          trace.add(entry);
          activeEntries[index] = entry;
        }
        // 达到 trace 上限后仍保留 warp 重入计数，用于识别大循环体死循环。
        if (command.tag == 'warp') {
          final reentries = (warpReentriesSinceDecision[index] ?? 0) + 1;
          warpReentriesSinceDecision[index] = reentries;
          if (reentries > maxWarpReentriesWithoutDecision) {
            warpLoopDetected = true;
            stopRecordingAfterLimit = true;
            return;
          }
        }
        if (!recording || entry == null) return;
        if (trace.length >= maxTraceEntries) {
          traceLimitReached = true;
          stopRecordingAfterLimit = true;
          return;
        }
        if (index >= startCommand && index < endCommand) {
          coveredBeats.add(beatRef);
          if (activeBeat?.beatRef != beatRef) {
            final snapshot = _stageSummary(engine.state);
            activeBeat
              ?..exitState = snapshot
              ..endMs = timeMs;
            activeBeat = PreviewBeatSummary(
              beatRef,
              entry.beatLabel,
              timeMs,
              entry.commandRef,
              snapshot,
            );
            beatSummaries.add(activeBeat!);
          }
          if (command.tag == 'video') videoHits.add(commandRefFor(index));
        }
        if (request.samples.isEmpty &&
            index >= startCommand &&
            index < endCommand) {
          final range = ranges[(beat.$1, beat.$2)];
          final isFirst = range != null && range.$1 == index;
          final isLast = range != null && range.$2 - 1 == index;
          if (isFirst) {
            _addPending(pendingSamples, index, 0, '${entry.beatLabel} · 首帧');
          }
          if (isLast && !isFirst) {
            _addPending(pendingSamples, index, 0, '${entry.beatLabel} · 尾帧');
          }
          if (_transitionTags.contains(command.tag)) {
            _addPending(pendingSamples, index, 0, '${entry.beatLabel} · 转场前');
            _addPending(pendingSamples, index, 150, '${entry.beatLabel} · 转场中');
            _addPending(pendingSamples, index, 400, '${entry.beatLabel} · 转场后');
          }
        }
      },
      onReturn: (index, timeMs, blocking) {
        final entry = activeEntries[index];
        if (entry == null) return;
        entry
          ..endMs = timeMs
          ..blocking = blocking || (timeMs - entry.startMs > 0.5)
          ..dialogueVisibleAtEnd = engine.state.dialogueVisible;
        if (index >= startCommand && index < endCommand) {
          final beat = activeBeat;
          if (beat == null) return;
          beat.lastCommandRef = entry.commandRef;
          beat.endMs = timeMs;
          if (entry.tag == 'delay') beat.fixedDelayMs += entry.durationMs;
          if (entry.tag == 'subtitle') {
            currentSubtitle = engine.state.subtitle == null ? null : index;
            if (engine.waitingInput && currentSubtitle != null) {
              beat.subtitleStops++;
              if (beat.textRefs.length < 6) beat.textRefs.add(entry.commandRef);
            }
            checkSubtitle(index, timeMs);
          } else if (!engine.state.dialogueVisible) {
            lastOverlap = null;
          }
        } else if (entry.tag == 'subtitle') {
          currentSubtitle = engine.state.subtitle == null ? null : index;
        }
      },
      onSkipped: (index, command, timeMs, reason) {
        final entry = activeEntries[index];
        if (entry == null) return;
        entry.skippedReason = reason;
        if (reason == 'unsupported_tag' &&
            index >= startCommand &&
            index < endCommand &&
            unsupportedRefs.add(index)) {
          issues.add(
            PreviewIssue(
              code: PreviewIssueCodes.unsupportedCommand,
              message: '运行时跳过了 [${command.tag}]。请核对其是否影响本次要求的演出。',
              severity: PreviewIssueSeverity.warning,
              commandRef: entry.commandRef,
              beatRef: entry.beatRef,
            ),
          );
        }
      },
      onDialogue: (index, speaker, text, timeMs) {
        dialogue.add(
          _DialogueRecord(
            commandIndex: index,
            speaker: speaker,
            text: text,
            timeMs: timeMs,
          ),
        );
        final entry = activeEntries[index];
        if (entry != null) entry.dialogueText = text;
        if (text.trim().isNotEmpty &&
            index >= startCommand &&
            index < endCommand) {
          final beat = activeBeat;
          if (beat == null) return;
          beat.dialogueCount++;
          if (speaker.trim().isEmpty) {
            beat.narrationCount++;
          } else {
            beat.speakers.add(speaker);
          }
          if (beat.textRefs.length < 6) beat.textRefs.add(commandRefFor(index));
          checkSubtitle(index, timeMs);
          final resolver = characterNameResolver;
          final trimmedSpeaker = speaker.trim();
          final priorFocus = lastFocus;
          lastFocus = null;
          if (resolver != null &&
              trimmedSpeaker.isNotEmpty &&
              !RegExp(r'^[?？]+$').hasMatch(trimmedSpeaker) &&
              engine.state.blockerAlpha < 0.99 &&
              engine.state.images.every((image) => image.alpha < 0.99)) {
            final visibleBySlot = <String, StageCharacter>{};
            for (final node in engine.state.characters) {
              if (node.alpha * node.contentAlpha <= 0.2) continue;
              visibleBySlot[node.slot] = node;
            }
            if (visibleBySlot.length >= 2) {
              final normalizedSpeaker = trimmedSpeaker.toLowerCase();
              final matchedSlots = <String>[];
              for (final slotEntry in visibleBySlot.entries) {
                final nodeName = slotEntry.value.name;
                final resolved = resolver(nodeName)?.trim();
                if (resolved == null ||
                    resolved.isEmpty ||
                    resolved == nodeName) {
                  continue;
                }
                if (resolved.toLowerCase() == normalizedSpeaker) {
                  matchedSlots.add(slotEntry.key);
                }
              }
              if (matchedSlots.length == 1) {
                final targetSlot = matchedSlots.first;
                final targetBrightness = visibleBySlot[targetSlot]!.brightness;
                final brightSlots = [
                  for (final slotEntry in visibleBySlot.entries)
                    if (slotEntry.key != targetSlot &&
                        slotEntry.value.brightness >= 0.75)
                      slotEntry.key,
                ];
                if (targetBrightness < 0.75 && brightSlots.isNotEmpty) {
                  final evidence = [
                    'speaker=$trimmedSpeaker',
                    'speakerSlot=$targetSlot',
                    'brightSlots=${brightSlots.join(',')}',
                  ];
                  final previous =
                      priorFocus?.beatRef == beat.beatRef &&
                          priorFocus?.evidence.join('|') == evidence.join('|')
                      ? priorFocus
                      : null;
                  final issue = PreviewIssue(
                    code: PreviewIssueCodes.speakerFocusMismatch,
                    message:
                        '说话人「$trimmedSpeaker」位于 $targetSlot，当前高亮 ${brightSlots.join(',')}。请结合视角核对，听者反应镜头可以保留。',
                    severity: PreviewIssueSeverity.warning,
                    commandRef: previous?.commandRef ?? commandRefFor(index),
                    beatRef: beat.beatRef,
                    observedMs: previous?.observedMs ?? timeMs,
                    evidence: evidence,
                    lastCommandRef: previous == null
                        ? null
                        : commandRefFor(index),
                    occurrences: (previous?.occurrences ?? 0) + 1,
                  );
                  addPerformanceIssue(issue, previous);
                  lastFocus = issue;
                }
              }
            }
          }
        }
        if (request.samples.isEmpty &&
            text.trim().isNotEmpty &&
            index >= startCommand &&
            index < endCommand) {
          final previous = dialogue.length > 1
              ? dialogue[dialogue.length - 2]
              : null;
          if (previous == null || previous.speaker != speaker) {
            atSamples.add(_FrameTarget(label: '对白切换 · $speaker', atMs: timeMs));
          }
        }
      },
      onDecision: (index, choices, chosenValue, timeMs) {
        final beat = beatByCommand[index] ?? (0, 0);
        final beatRef = beatRefFor(beat.$1, beat.$2);
        if (chosenValue == null) {
          decisions.add(
            PreviewDecisionTrace(
              commandIndex: index,
              commandRef: commandRefFor(index),
              beatRef: beatRef,
              choices: List<String>.of(choices),
              disabledValues: [
                for (final choice in engine.state.choices)
                  if (choice.disabled &&
                      !engine.state.choices.any(
                        (other) =>
                            other.value == choice.value && !other.disabled,
                      ))
                    choice.value,
              ],
              reachedAtMs: timeMs,
            ),
          );
        } else {
          final existing = decisions
              .where((d) => d.commandIndex == index)
              .toList();
          if (existing.isEmpty) {
            decisions.add(
              PreviewDecisionTrace(
                commandIndex: index,
                commandRef: commandRefFor(index),
                beatRef: beatRef,
                choices: List<String>.of(choices),
                reachedAtMs: timeMs,
                chosenValue: chosenValue,
              ),
            );
          } else {
            existing.last.chosenValue = chosenValue;
          }
        }
      },
    );

    engine = StoryEngine(
      compiled.script,
      audio: audioRecorder,
      variables: effectiveCatalog.variables,
      effectAssets: prepared?.effectAssets ?? const {},
      characterArtSize: prepared?.characterArtSize,
      imageNaturalWidth: prepared?.imageNaturalWidth,
      typingInterval: Duration(
        milliseconds:
            (request.profile == PreviewProfile.export
                    ? 0
                    : request.playback.typingIntervalMs)
                .round(),
      ),
      autoWaitSeconds: request.profile == PreviewProfile.export
          ? 0.0
          : request.playback.autoWaitSeconds,
      doctorName: request.playback.doctorName,
      manualClock: true,
      randomSeed: 7,
      observer: observer,
    );
    engine.setAutoMode('button_auto');

    var status = PreviewStatus.completed;
    var truncated = false;
    var cancelled = false;
    var elapsedMs = 0.0;
    var step = 0;
    var frameCounter = 0;
    Uint8List? lastPng;
    var imageOmitted = false;
    var omittedStart = 0.0;
    var omittedEnd = 0.0;

    final renderer = stageRenderer;
    final rendererHasVisualAssets =
        renderer != null && renderer.hasVisualAssets;
    final layout = request.width >= request.height
        ? VideoCanvasLayout.landscape16x9
        : VideoCanvasLayout.portrait9x16;

    Future<void> renderPending(double nowMs) async {
      if (!request.wants(PreviewEvidenceKind.frames) &&
          !request.wants(PreviewEvidenceKind.contactSheet)) {
        return;
      }
      final ready = <_FrameTarget, double>{};
      for (final sample in List<_FrameTarget>.of(atSamples)) {
        final target = sample.atMs;
        if (target != null && nowMs + .001 >= target) {
          ready[sample] = target;
          atSamples.remove(sample);
        }
      }
      for (final sample in List<_FrameTarget>.of(pendingSamples)) {
        final index = sample.commandIndex;
        if (index == null) continue;
        final entry = activeEntries[index];
        if (entry == null) continue;
        final target = entry.startMs + sample.offsetMs;
        if (entry.skippedReason != null) {
          pendingSamples.remove(sample);
          continue;
        }
        if (nowMs + .001 >= target ||
            (entry.blocking &&
                entry.endMs != null &&
                entry.endMs! >= target - 0.001) ||
            (entry.endMs != null && !entry.blocking && sample.offsetMs == 0)) {
          ready[sample] = target;
          pendingSamples.remove(sample);
        }
      }
      if (ready.isEmpty) return;
      for (final entry
          in ready.entries.toList()
            ..sort((a, b) => a.value.compareTo(b.value))) {
        if (token.isCancelled) return;
        if (frames.length >= request.maxFrames) {
          warnings.add('画面采样已达上限 ${request.maxFrames} 张');
          issues.add(
            PreviewIssue(
              code: PreviewIssueCodes.frameLimit,
              message: '画面采样已达上限 ${request.maxFrames} 张',
              severity: PreviewIssueSeverity.warning,
            ),
          );
          pendingSamples.clear();
          atSamples.clear();
          return;
        }
        final sample = entry.key;
        final targetMs = entry.value;
        final beatEntry = _traceAt(trace, nowMs);
        final objects = _visibleObjects(engine.state);
        Uint8List? png;
        if (rendererHasVisualAssets) {
          try {
            png = await renderer.renderFrame(
              PreviewRenderRequest(
                state: engine.state,
                width: request.width,
                height: request.height,
                layout: layout,
                isTyping: engine.typing,
                highlightedChoiceValue: engine.state.choices
                    .where((choice) => !choice.disabled)
                    .firstOrNull
                    ?.value,
                headerTitle: request.headerTitle,
                headerSubtitle: request.headerSubtitle,
              ),
            );
          } catch (error) {
            warnings.add('离屏渲染失败：$error');
          }
        }
        frameCounter++;
        final frameId = 'f${frameCounter.toString().padLeft(3, '0')}';
        var omitted = renderer != null && !rendererHasVisualAssets;
        if (png != null) {
          if (lastPng != null && _bytesEqual(lastPng, png)) {
            omitted = true;
            if (!imageOmitted) {
              imageOmitted = true;
              omittedStart = targetMs;
            }
            omittedEnd = targetMs;
            png = null;
          } else {
            if (imageOmitted) {
              omittedRanges.add(PreviewTimeRange(omittedStart, omittedEnd));
              imageOmitted = false;
            }
            lastPng = png;
          }
        }
        frames.add(
          PreviewFrame(
            frameId: frameId,
            requestedMs: targetMs,
            actualMs: nowMs,
            beatLabel: beatEntry?.beatLabel ?? request.project.title,
            beatRef: beatEntry?.beatRef ?? beatRefFor(0, 0),
            commandRef: sample.commandIndex == null
                ? null
                : commandRefFor(sample.commandIndex!),
            label: sample.label,
            visibleObjects: objects,
            pngBytes: png,
            imageOmitted: omitted,
            width: request.width,
            height: request.height,
          ),
        );
      }
    }

    if (token.isCancelled) {
      return _failedReport(
        reportId: reportId,
        createdAt: createdAt,
        request: request,
        status: PreviewStatus.cancelled,
        issues: [
          ...issues,
          const PreviewIssue(
            code: PreviewIssueCodes.cancelled,
            message: '试播已取消',
          ),
        ],
        warnings: warnings,
        trace: trace,
        frames: frames,
        omittedRanges: omittedRanges,
        dialogue: dialogue,
        audioEvents: const [],
        conditions: const [],
        coveredBeats: coveredBeats,
        decisions: decisions,
        uncovered: const [],
        skippedVideo: videoHits,
        rangeStart: startCommand,
        rangeEnd: endCommand,
        totalDurationMs: 0,
        continuityMode: continuityMode,
        audioFeatures: null,
      );
    }

    try {
      if (executionStart == 0) {
        unawaited(engine.start());
      } else {
        final rebuilt = await engine.rebuildBefore(
          executionStart,
          resumeAudio: true,
          revealText: true,
          choiceOverrides: request.route.byCommandIndex,
        );
        if (!rebuilt) {
          issues.add(
            PreviewIssue(
              code: PreviewIssueCodes.routeUnreachable,
              message: '无法定位到所选起点 ${commandRefFor(executionStart)}，可能位于不可达分支',
              commandRef: commandRefFor(executionStart),
            ),
          );
          return _failedReport(
            reportId: reportId,
            createdAt: createdAt,
            request: request,
            status: PreviewStatus.failed,
            issues: issues,
            warnings: warnings,
            trace: trace,
            frames: frames,
            omittedRanges: omittedRanges,
            dialogue: dialogue,
            audioEvents: const [],
            conditions: const [],
            coveredBeats: coveredBeats,
            decisions: decisions,
            uncovered: const [],
            skippedVideo: videoHits,
            rangeStart: startCommand,
            rangeEnd: endCommand,
            totalDurationMs: 0,
            continuityMode: continuityMode,
            audioFeatures: null,
          );
        }
        unawaited(engine.advance());
      }
      await engine.drainMicrotasks();
    } catch (error) {
      return _failedReport(
        reportId: reportId,
        createdAt: createdAt,
        request: request,
        status: PreviewStatus.failed,
        issues: [
          ...issues,
          PreviewIssue(
            code: PreviewIssueCodes.runFailed,
            message: '试播启动失败：$error',
          ),
        ],
        warnings: warnings,
        trace: trace,
        frames: frames,
        omittedRanges: omittedRanges,
        dialogue: dialogue,
        audioEvents: const [],
        conditions: const [],
        coveredBeats: coveredBeats,
        decisions: decisions,
        uncovered: const [],
        skippedVideo: videoHits,
        rangeStart: startCommand,
        rangeEnd: endCommand,
        totalDurationMs: 0,
        continuityMode: continuityMode,
        audioFeatures: null,
      );
    }

    try {
      while (true) {
        if (token.isCancelled) {
          cancelled = true;
          status = PreviewStatus.cancelled;
          break;
        }
        if (traceLimitReached ||
            warpLoopDetected ||
            engine.advanceLoopAborted) {
          if (engine.advanceLoopAborted) warpLoopDetected = true;
          truncated = true;
          status = PreviewStatus.truncated;
          if (warpLoopDetected) break;
        }
        if (!engine.running && engine.state.choices.isNotEmpty) {
          final decisionIndex = engine.cursor - 1;
          final enabled = engine.state.choices
              .where((choice) => !choice.disabled)
              .toList(growable: false);
          final requested = request.route.valueFor(decisionIndex);
          if (enabled.isEmpty) {
            status = PreviewStatus.failed;
            issues.add(
              PreviewIssue(
                code: PreviewIssueCodes.routeUnreachable,
                message: '分支 ${commandRefFor(decisionIndex)} 没有可选选项',
                commandRef: commandRefFor(decisionIndex),
              ),
            );
            break;
          }
          var value = requested ?? enabled.first.value;
          if (requested != null &&
              !enabled.any((choice) => choice.value == requested)) {
            issues.add(
              PreviewIssue(
                code: PreviewIssueCodes.routeUnreachable,
                message: '分支 ${commandRefFor(decisionIndex)} 不存在选项 $requested',
                commandRef: commandRefFor(decisionIndex),
              ),
            );
            value = enabled.first.value;
          }
          unawaited(engine.choose(value));
          await engine.drainMicrotasks();
        }
        if (engine.cursor >= endCommand && !engine.running) break;
        if (engine.finished && !engine.running && engine.cursor >= endCommand) {
          break;
        }
        if (step >= request.maxSteps) {
          truncated = true;
          status = PreviewStatus.truncated;
          break;
        }
        step++;
        elapsedMs += 1000.0 / request.fps;
        await engine.stepFrame(
          Duration(microseconds: (elapsedMs * 1000).round()),
        );
        await engine.drainMicrotasks();
        await renderPending(engine.playbackMicros / 1000.0);
        if (engine.playbackMicros / 1000.0 > request.maxDurationMs) {
          truncated = true;
          status = PreviewStatus.truncated;
          break;
        }
      }
      await renderPending(engine.playbackMicros / 1000.0);
      if (request.sampleRouteEnd &&
          frames.length < request.maxFrames &&
          status == PreviewStatus.completed &&
          activeBeat != null) {
        final now = engine.playbackMicros / 1000.0;
        if (frames.isEmpty ||
            frames.last.actualMs < now - 0.001 ||
            frames.last.beatRef != activeBeat!.beatRef) {
          atSamples.add(_FrameTarget(label: '路线终点', atMs: now));
          await renderPending(now);
        }
      }
    } catch (error) {
      status = PreviewStatus.failed;
      issues.add(
        PreviewIssue(
          code: PreviewIssueCodes.runFailed,
          message: '试播执行失败：$error',
        ),
      );
    }

    if (imageOmitted) {
      omittedRanges.add(PreviewTimeRange(omittedStart, omittedEnd));
    }
    if (cancelled) {
      issues.add(
        const PreviewIssue(
          code: PreviewIssueCodes.cancelled,
          message: '试播任务已取消，未完成的分镜不计入验收',
          severity: PreviewIssueSeverity.blocking,
        ),
      );
    }
    final terminalTime = engine.playbackMicros / 1000.0;
    final finalBeat = activeBeat;
    if (finalBeat != null) {
      finalBeat.exitState = _stageSummary(engine.state);
      finalBeat.endMs = terminalTime;
    }
    engine.dispose();
    if (truncated) {
      final lastDecisionIndex = trace.lastIndexWhere(
        (entry) => entry.tag == 'decision',
      );
      final loopWarp = trace
          .skip(lastDecisionIndex + 1)
          .where((entry) => entry.tag == 'warp' && entry.reentryCount > 1)
          .lastOrNull;
      final playbackLoop =
          warpLoopDetected || engine.advanceLoopAborted || loopWarp != null;
      issues.add(
        PreviewIssue(
          code: PreviewIssueCodes.truncatedLimit,
          message: '试播达到步数或时长上限，后续范围未验证',
          severity: playbackLoop
              ? PreviewIssueSeverity.blocking
              : PreviewIssueSeverity.warning,
          expectedMs: request.maxDurationMs,
          observedMs: terminalTime,
        ),
      );
      if (playbackLoop) {
        final loopEntry = loopWarp ?? trace.lastOrNull;
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.playbackLoop,
            message: '路线反复执行同一个跳转且没有新的选项推进',
            commandRef: loopWarp?.commandRef ?? loopEntry?.commandRef,
            beatRef: loopWarp?.beatRef ?? loopEntry?.beatRef,
          ),
        );
      }
    }
    for (final ref in videoHits) {
      issues.add(
        PreviewIssue(
          code: PreviewIssueCodes.videoSkipped,
          message: '该指令为剧情视频，离屏试播不渲染视频，画面待人工复核',
          severity: PreviewIssueSeverity.warning,
          commandRef: ref,
        ),
      );
    }

    final totalDurationMs = _maxEndTime(trace, terminalTime);
    var fixedDelayMs = 0.0;
    for (final entry in trace) {
      if (entry.tag == 'delay' &&
          entry.endMs != null &&
          entry.endMs! > entry.startMs) {
        fixedDelayMs += entry.endMs! - entry.startMs;
      }
    }
    final refByLine = {
      for (final (index, command) in commands.indexed)
        command.line: commandRefFor(index),
    };
    final audioEvents = _audioEvents(audioRecorder.events, refByLine);
    final conditions = status != PreviewStatus.completed
        ? const <PreviewCheckResult>[]
        : _evaluateChecks(
            request: request,
            trace: trace,
            audioEvents: audioEvents,
            dialogue: dialogue,
            compiled: compiled,
            startCommand: startCommand,
            endCommand: endCommand,
            totalDurationMs: totalDurationMs,
            issues: issues,
          );

    // 请求了但未到达/未按指定值选择的路线必须显式报告。
    for (final entry in request.route.byCommandIndex.entries) {
      final decision = decisions
          .where((item) => item.commandIndex == entry.key)
          .lastOrNull;
      if (decision == null && status == PreviewStatus.completed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.routeUnreachable,
            message: '路线指定的分支 ${commandRefFor(entry.key)} 未被执行',
            commandRef: commandRefFor(entry.key),
          ),
        );
      } else if (decision != null && decision.chosenValue != entry.value) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.routeUnreachable,
            message:
                '分支 ${commandRefFor(entry.key)} 实际选择 ${decision.chosenValue}，与路线 ${entry.value} 不一致',
            commandRef: commandRefFor(entry.key),
          ),
        );
      }
    }

    final uncovered = _uncoveredDecisions(
      commands,
      decisions,
      startCommand,
      endCommand,
      request,
      beatByCommand,
    );
    final sentFrameIds = <String>{
      for (final frame in frames)
        if (frame.pngBytes != null) frame.frameId,
    };
    if (request.wants(PreviewEvidenceKind.frames) &&
        renderer != null &&
        !rendererHasVisualAssets) {
      warnings.add('离屏渲染器未加载可见纹理，已跳过 PNG 渲染以避免生成全黑假帧，画面待人工复核');
    }
    final visualEvidenceRequested =
        request.wants(PreviewEvidenceKind.frames) ||
        request.wants(PreviewEvidenceKind.contactSheet);
    if (visualEvidenceRequested && sentFrameIds.isEmpty) {
      warnings.add('未生成可用画面（未注入渲染器或渲染失败），画面待人工复核');
      issues.add(
        PreviewIssue(
          code: PreviewIssueCodes.framesPendingReview,
          message: '未生成可用画面，画面待人工复核',
          severity: PreviewIssueSeverity.warning,
        ),
      );
    }

    Uint8List? contactSheet;
    final contactSheetFrameIds = <String>[];
    if (request.wants(PreviewEvidenceKind.contactSheet) &&
        rendererHasVisualAssets) {
      final tiles = frames
          .where((frame) => frame.pngBytes != null)
          .take(maxContactSheetTiles)
          .toList(growable: false);
      contactSheetFrameIds.addAll(tiles.map((frame) => frame.frameId));
      if (tiles.isNotEmpty) {
        try {
          contactSheet = await renderer.composeContactSheet(
            frames: tiles,
            width: request.width,
            height: request.height,
          );
        } catch (error) {
          warnings.add('接触表生成失败：$error');
        }
      }
    }

    AudioAcousticFeatures? audioFeatures;
    if (request.wants(PreviewEvidenceKind.audioFeatures)) {
      final bytes = request.audioWavBytes;
      audioFeatures = bytes == null
          ? const AudioAcousticFeatures.unavailable('试播请求未提供可分析音频源')
          : await audioFeatureExtractor.analyzeBytes(
              bytes,
              introDurationMs: request.audioIntroDurationMs,
            );
    }

    final partialVerification =
        videoHits.isNotEmpty || unsupportedRefs.isNotEmpty;
    final hasBlockingIssue = issues.any((issue) => issue.isBlocking);
    final failedCondition = conditions.any((condition) => !condition.passed);
    var verdict = PreviewVerdict.passed;
    if (status == PreviewStatus.failed || hasBlockingIssue || failedCondition) {
      verdict = PreviewVerdict.failed;
    } else if (status != PreviewStatus.completed ||
        partialVerification ||
        (visualEvidenceRequested && sentFrameIds.isEmpty)) {
      verdict = PreviewVerdict.partial;
    }

    return PreviewReport(
      reportId: reportId,
      createdAtMs: createdAt,
      request: request,
      status: status,
      verdict: verdict,
      continuityMode: continuityMode,
      totalDurationMs: totalDurationMs,
      rangeStartCommand: startCommand,
      rangeEndCommand: endCommand,
      trace: List.unmodifiable(trace),
      frames: List.unmodifiable(frames),
      omittedStaticRanges: List.unmodifiable(omittedRanges),
      dialogueIntervals: _dialogueIntervals(dialogue, request),
      audioEvents: List.unmodifiable(audioEvents),
      audioFeatures: audioFeatures,
      coveredBeats: Set.unmodifiable(coveredBeats),
      coveredDecisions: List.unmodifiable(decisions),
      uncoveredDecisions: List.unmodifiable(uncovered),
      skippedVideoCommands: List.unmodifiable(videoHits),
      conditions: List.unmodifiable(conditions),
      issues: List.unmodifiable(issues),
      warnings: List.unmodifiable(warnings),
      sentFrameIds: Set.unmodifiable(sentFrameIds),
      reviewedFrameIds: <String>{},
      contactSheetPng: contactSheet,
      contactSheetFrameIds: List.unmodifiable(contactSheetFrameIds),
      partialVerification: partialVerification,
      framesRenderedWithAssets: rendererHasVisualAssets,
      fixedDelayMs: fixedDelayMs,
      estimatedReadingSeconds: request.project.estimatedSeconds,
      beatSummaries: List.unmodifiable(beatSummaries),
    );
  }

  PreviewReport _failedReport({
    required String reportId,
    required int createdAt,
    required PreviewRequest request,
    required PreviewStatus status,
    required List<PreviewIssue> issues,
    required List<String> warnings,
    required List<PreviewCommandTrace> trace,
    required List<PreviewFrame> frames,
    required List<PreviewTimeRange> omittedRanges,
    required List<_DialogueRecord> dialogue,
    required List<PreviewAudioEvent> audioEvents,
    required List<PreviewCheckResult> conditions,
    required Set<String> coveredBeats,
    required List<PreviewDecisionTrace> decisions,
    required List<PreviewUncoveredDecision> uncovered,
    required List<String> skippedVideo,
    required int rangeStart,
    required int rangeEnd,
    required double totalDurationMs,
    required String continuityMode,
    required AudioAcousticFeatures? audioFeatures,
  }) => PreviewReport(
    reportId: reportId,
    createdAtMs: createdAt,
    request: request,
    status: status,
    verdict: PreviewVerdict.failed,
    continuityMode: continuityMode,
    totalDurationMs: totalDurationMs,
    rangeStartCommand: rangeStart,
    rangeEndCommand: rangeEnd,
    trace: List.unmodifiable(trace),
    frames: List.unmodifiable(frames),
    omittedStaticRanges: List.unmodifiable(omittedRanges),
    dialogueIntervals: _dialogueIntervals(dialogue, request),
    audioEvents: List.unmodifiable(audioEvents),
    audioFeatures: audioFeatures,
    coveredBeats: Set.unmodifiable(coveredBeats),
    coveredDecisions: List.unmodifiable(decisions),
    uncoveredDecisions: List.unmodifiable(uncovered),
    skippedVideoCommands: List.unmodifiable(skippedVideo),
    conditions: List.unmodifiable(conditions),
    issues: List.unmodifiable(issues),
    warnings: List.unmodifiable(warnings),
    sentFrameIds: const {},
    reviewedFrameIds: <String>{},
    contactSheetPng: null,
    contactSheetFrameIds: const [],
    partialVerification: false,
  );

  int _resolveStart(PreviewRequest request, CompiledProject compiled) {
    final range = request.range;
    if (range.fromCommand != null) {
      return range.fromCommand!.clamp(
        0,
        math.max(0, compiled.script.commands.length - 1),
      );
    }
    final found = compiled.ranges[(range.fromScene, range.fromBeat)];
    if (found == null) {
      throw FormatException('找不到起始分镜 b${range.fromScene}.${range.fromBeat}');
    }
    return found.$1;
  }

  int _resolveEnd(PreviewRequest request, CompiledProject compiled) {
    final range = request.range;
    if (range.toCommand != null) {
      return (range.toCommand! + 1).clamp(0, compiled.script.commands.length);
    }
    if (range.toScene == null && range.toBeat == null) {
      return compiled.script.commands.length;
    }
    final scene = range.toScene ?? range.fromScene;
    final beat = range.toBeat ?? range.fromBeat;
    final found = compiled.ranges[(scene, beat)];
    if (found == null) {
      throw FormatException('找不到结束分镜 b$scene.$beat');
    }
    return found.$2;
  }

  List<PreviewCheckResult> _evaluateChecks({
    required PreviewRequest request,
    required List<PreviewCommandTrace> trace,
    required List<PreviewAudioEvent> audioEvents,
    required List<_DialogueRecord> dialogue,
    required CompiledProject compiled,
    required int startCommand,
    required int endCommand,
    required double totalDurationMs,
    required List<PreviewIssue> issues,
  }) {
    final results = <PreviewCheckResult>[];
    String refOf(int? index) => index == null
        ? 'c-1'
        : (request.commandRefByIndex?[index] ?? 'c$index');
    PreviewCommandTrace? entryFor(int? index) {
      if (index == null) return null;
      return trace
          .where(
            (entry) =>
                entry.commandIndex == index && entry.skippedReason == null,
          )
          .lastOrNull;
    }

    for (final check in request.checks.startGapMs) {
      final from = entryFor(check.resolvedFrom);
      final to = entryFor(check.resolvedTo);
      final measured = from == null || to == null
          ? null
          : to.startMs - from.startMs;
      final passed =
          measured != null &&
          (measured - check.targetMs).abs() <= check.toleranceMs;
      results.add(
        PreviewCheckResult(
          kind: 'startGapMs',
          passed: passed,
          commandRef: check.toCommandRef ?? refOf(check.resolvedTo),
          targetMs: check.targetMs,
          measuredMs: measured,
          detail: passed
              ? '起点指令开始到目标指令开始的间隔符合预期'
              : '期望 ${check.targetMs}±${check.toleranceMs}ms，实测 ${measured?.toStringAsFixed(1) ?? '未执行'}ms',
        ),
      );
      if (!passed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.timingMismatch,
            message: '换景间隔不符合预期',
            commandRef: check.toCommandRef ?? refOf(check.resolvedTo),
            expectedMs: check.targetMs,
            observedMs: measured,
            evidence: [
              if (from != null) 'from: ${from.commandRef} end=${from.endMs}',
              if (to != null) 'to: ${to.commandRef} start=${to.startMs}',
            ],
          ),
        );
      }
    }

    for (final check in request.checks.dialogueCleared) {
      final entry = entryFor(check.resolvedCommandIndex);
      final cleared = entry != null && !entry.dialogueVisibleAtEnd;
      results.add(
        PreviewCheckResult(
          kind: 'dialogueCleared',
          passed: cleared,
          commandRef: check.commandRef ?? refOf(check.resolvedCommandIndex),
          detail: cleared
              ? '指令结束时对话框已清空'
              : entry == null
              ? '目标指令未执行'
              : '指令结束时对话框仍然可见',
        ),
      );
      if (!cleared) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.dialogueNotCleared,
            message: entry == null ? '目标指令未执行，无法确认对话框清空' : '对话框未清空',
            commandRef: check.commandRef ?? refOf(check.resolvedCommandIndex),
            evidence: [
              if (entry != null)
                'dialogueVisibleAtEnd=${entry.dialogueVisibleAtEnd}',
            ],
          ),
        );
      }
    }

    for (final check in request.checks.musicFadeMs) {
      final index = check.resolvedCommandIndex;
      final entry = entryFor(index);
      final event = entry == null
          ? null
          : audioEvents
                .where(
                  (event) =>
                      event.isMusic &&
                      event.action == 'stop' &&
                      event.commandRef == entry.commandRef &&
                      (event.timeMs - entry.startMs).abs() <= 1,
                )
                .lastOrNull;
      final measured = event?.fadeMs;
      final passed =
          measured != null &&
          (measured - check.targetMs).abs() <= check.toleranceMs;
      results.add(
        PreviewCheckResult(
          kind: 'musicFadeMs',
          passed: passed,
          commandRef: check.commandRef ?? refOf(index),
          targetMs: check.targetMs,
          measuredMs: measured,
          detail: passed
              ? '音乐淡出时长符合预期'
              : '期望 ${check.targetMs}±${check.toleranceMs}ms，实测 ${measured?.toStringAsFixed(1) ?? '无音乐事件'}ms',
        ),
      );
      if (!passed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.musicFadeMismatch,
            message: '音乐淡出时长与预期不一致',
            commandRef: check.commandRef ?? refOf(index),
            expectedMs: check.targetMs,
            observedMs: measured,
          ),
        );
      }
    }

    final duration = request.checks.durationRangeMs;
    if (duration != null) {
      final passed =
          (duration.minMs == null || totalDurationMs >= duration.minMs!) &&
          (duration.maxMs == null || totalDurationMs <= duration.maxMs!);
      results.add(
        PreviewCheckResult(
          kind: 'durationRangeMs',
          passed: passed,
          targetMs: duration.maxMs ?? duration.minMs,
          measuredMs: totalDurationMs,
          detail: passed ? '总时长在允许范围内' : '总时长超出允许范围',
        ),
      );
      if (!passed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.durationOutOfRange,
            message: '总时长超出允许范围',
            expectedMs: duration.maxMs ?? duration.minMs,
            observedMs: totalDurationMs,
          ),
        );
      }
    }

    if (request.checks.verbatimDialogue) {
      final failures = <String>[];
      final executedIndexes = {
        for (final entry in trace)
          if (entry.skippedReason == null) entry.commandIndex,
      };
      final linesByIndex = {
        for (final record in dialogue) record.commandIndex: record.text,
      };
      for (var i = startCommand; i < endCommand; i++) {
        if (!executedIndexes.contains(i)) continue;
        final command = compiled.script.commands[i];
        if (command.tag != 'dialogue' && command.tag != 'dialog') continue;
        final expected = StoryEngine.replaceNickname(
          command.value('text').replaceAll(r'\n', '\n'),
          request.playback.doctorName,
        );
        if (expected.trim().isEmpty) continue;
        final text = linesByIndex[i] ?? '';
        if (!_dialogueMatches(text, expected)) {
          failures.add(request.commandRefByIndex?[i] ?? 'c$i');
        }
      }
      final passed = failures.isEmpty;
      results.add(
        PreviewCheckResult(
          kind: 'verbatimDialogue',
          passed: passed,
          detail: passed ? '对白与脚本一致' : '以下指令对白与脚本不一致：${failures.join(', ')}',
        ),
      );
      if (!passed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.dialogueNotVerbatim,
            message: '对白与脚本不一致',
            evidence: failures,
          ),
        );
      }
    }

    if (request.checks.audioStopped) {
      final activeMusic = <String>{};
      for (final event in audioEvents.where((item) => item.isMusic)) {
        if (event.action == 'play') {
          activeMusic.add(event.channel);
        } else if (event.action == 'stop') {
          activeMusic.remove(event.channel);
        }
      }
      final passed = activeMusic.isEmpty;
      results.add(
        PreviewCheckResult(
          kind: 'audioStopped',
          passed: passed,
          detail: passed ? '结束时没有残留音乐' : '结束时仍在播放：${activeMusic.join(', ')}',
        ),
      );
      if (!passed) {
        issues.add(
          PreviewIssue(
            code: PreviewIssueCodes.audioNotStopped,
            message: '试播结束时仍有音乐未停止',
            evidence: activeMusic.toList(),
          ),
        );
      }
    }
    return results;
  }
}

// ---------------------------------------------------------------------------
// 观察者适配
// ---------------------------------------------------------------------------

class _RecordingObserver extends StoryEngineObserver {
  _RecordingObserver({
    required this.onStart,
    required this.onReturn,
    required this.onSkipped,
    required this.onDialogue,
    required this.onDecision,
  });

  final void Function(int index, StoryCommand command, double timeMs) onStart;
  final void Function(int index, double timeMs, bool blocking) onReturn;
  final void Function(
    int index,
    StoryCommand command,
    double timeMs,
    String reason,
  )
  onSkipped;
  final void Function(int index, String speaker, String text, double timeMs)
  onDialogue;
  final void Function(
    int index,
    List<String> choices,
    String? chosenValue,
    double timeMs,
  )
  onDecision;

  @override
  void onCommandStart(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    int reentryCount,
  ) => onStart(commandIndex, command, timeMs);

  @override
  void onCommandReturn(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    bool blocking,
    int reentryCount,
  ) => onReturn(commandIndex, timeMs, blocking);

  @override
  void onCommandSkipped(
    int commandIndex,
    StoryCommand command,
    double timeMs,
    String reason,
  ) => onSkipped(commandIndex, command, timeMs, reason);

  @override
  void onDialogueChanged(
    int commandIndex,
    String speaker,
    String text,
    double timeMs,
  ) => onDialogue(commandIndex, speaker, text, timeMs);

  @override
  void onDecisionReached(
    int commandIndex,
    List<String> choices,
    String? chosenValue,
    double timeMs,
  ) => onDecision(commandIndex, choices, chosenValue, timeMs);
}

// ---------------------------------------------------------------------------
// 辅助函数
// ---------------------------------------------------------------------------

const _transitionTags = {
  'background',
  'image',
  'scene',
  'blocker',
  'largebg',
  'largeimg',
  'gridbg',
  'verticalbg',
  'cg',
  'black',
  'curtain',
  'fade',
};

void _addPending(
  List<_FrameTarget> samples,
  int commandIndex,
  double offsetMs,
  String label,
) {
  final exists = samples.any(
    (sample) =>
        sample.commandIndex == commandIndex &&
        (sample.offsetMs - offsetMs).abs() < 0.5,
  );
  if (!exists) {
    samples.add(
      _FrameTarget(
        label: label,
        commandIndex: commandIndex,
        offsetMs: offsetMs,
      ),
    );
  }
}

PreviewCommandTrace? _traceAt(List<PreviewCommandTrace> trace, double timeMs) {
  PreviewCommandTrace? best;
  for (final entry in trace) {
    if (entry.startMs <= timeMs + .001) best = entry;
  }
  return best;
}

List<PreviewVisibleObject> _visibleObjects(StageState state) {
  final objects = <PreviewVisibleObject>[];
  var layer = 0;
  for (final image in state.backgrounds) {
    objects.add(
      PreviewVisibleObject(
        kind: 'background',
        key: image.key,
        slot: 'background',
        layer: layer++,
        alpha: image.alpha,
      ),
    );
  }
  for (final character in state.characters) {
    objects.add(
      PreviewVisibleObject(
        kind: 'character',
        key: character.name,
        slot: character.slot,
        layer: layer++,
        alpha: character.alpha,
      ),
    );
  }
  for (final image in state.images) {
    objects.add(
      PreviewVisibleObject(
        kind: image.cg ? 'cg' : 'image',
        key: image.key,
        slot: 'image',
        layer: layer++,
        alpha: image.alpha,
      ),
    );
  }
  for (final effect in state.effects) {
    objects.add(
      PreviewVisibleObject(
        kind: 'effect',
        key: effect.group,
        slot: 'effect',
        layer: layer++,
        alpha: effect.alpha,
      ),
    );
  }
  if (state.dialogueVisible) {
    objects.add(
      PreviewVisibleObject(
        kind: 'dialogue',
        key: state.speaker,
        slot: 'dialogue',
        layer: layer++,
        alpha: state.dialogueAlpha,
      ),
    );
  }
  return objects;
}

Map<String, Object?> _stageSummary(StageState state) => {
  'backgrounds': [
    for (final image in state.backgrounds)
      if (image.alpha > 0.1) image.key,
  ],
  'images': [
    for (final image in state.images)
      if (image.alpha > 0.1) image.key,
  ],
  'characters': [
    for (final character in state.characters)
      if (character.alpha * character.contentAlpha > 0.2)
        {
          'slot': character.slot,
          'key': character.name,
          'bright': character.brightness >= 0.75,
        },
  ],
  'dialogueVisible': state.dialogueVisible && state.dialogueAlpha > 0.1,
  'subtitleVisible':
      state.subtitle?.visible == true && (state.subtitle?.alpha ?? 0) > 0.1,
  if (state.stickers.isNotEmpty)
    'stickerIds': state.stickers.keys.take(8).toList(),
  if (state.blockerAlpha > 0.1) 'blockerAlpha': _round(state.blockerAlpha),
};

List<PreviewDialogueInterval> _dialogueIntervals(
  List<_DialogueRecord> records,
  PreviewRequest request,
) => [
  for (final record in records)
    PreviewDialogueInterval(
      commandIndex: record.commandIndex,
      commandRef:
          request.commandRefByIndex?[record.commandIndex] ??
          'c${record.commandIndex}',
      speaker: record.speaker,
      text: record.text,
      startMs: record.timeMs,
    ),
];

List<PreviewAudioEvent> _audioEvents(
  List<RecordedAudioEvent> events,
  Map<int, String> refByLine,
) => [
  for (final event in events)
    PreviewAudioEvent.fromRecorded(
      event,
      commandRef: refByLine[event.sourceLine],
    ),
];

List<PreviewUncoveredDecision> _uncoveredDecisions(
  List<StoryCommand> commands,
  List<PreviewDecisionTrace> decisions,
  int startCommand,
  int endCommand,
  PreviewRequest request,
  Map<int, (int, int)> beatByCommand,
) {
  String? beatRefForCommand(int index) {
    final beat = beatByCommand[index];
    if (beat == null) return null;
    return request.beatRefByCoord?['${beat.$1}.${beat.$2}'] ??
        'b${beat.$1}.${beat.$2}';
  }

  final result = <PreviewUncoveredDecision>[];
  for (var i = startCommand; i < endCommand && i < commands.length; i++) {
    final command = commands[i];
    if (command.tag != 'decision') continue;
    final decision = decisions
        .where((item) => item.commandIndex == i)
        .lastOrNull;
    if (decision == null) {
      final options = command.value('options');
      if (options.isEmpty) continue;
      final values = command.value('values').split(';');
      final declaredValues = {
        for (final (index, option) in options.split(';').indexed)
          if (!option.startsWith('&'))
            (index < values.length
                    ? int.tryParse(values[index].trim()) ?? 0
                    : 0)
                .toString(),
      }.toList(growable: false);
      if (declaredValues.isEmpty) continue;
      result.add(
        PreviewUncoveredDecision(
          commandIndex: i,
          commandRef: request.commandRefByIndex?[i] ?? 'c$i',
          beatRef: beatRefForCommand(i) ?? 'b?',
          reached: false,
          uncoveredValues: declaredValues,
        ),
      );
      continue;
    }
    final uncovered = {
      for (final value in decision.choices)
        if (value != decision.chosenValue &&
            !decision.disabledValues.contains(value))
          value,
    }.toList(growable: false);
    if (uncovered.isNotEmpty) {
      result.add(
        PreviewUncoveredDecision(
          commandIndex: i,
          commandRef: decision.commandRef,
          beatRef: decision.beatRef,
          reached: true,
          uncoveredValues: uncovered,
        ),
      );
    }
  }
  return result;
}

double _maxEndTime(List<PreviewCommandTrace> trace, double fallback) {
  var maxEnd = 0.0;
  for (final entry in trace) {
    final end = entry.endMs ?? entry.startMs;
    if (end > maxEnd) maxEnd = end;
  }
  return math.max(maxEnd, fallback);
}

bool _dialogueMatches(String actual, String expected) {
  String normalize(String value) =>
      value.replaceAll(RegExp(r'\s+'), ' ').trim();
  final a = normalize(actual);
  final b = normalize(expected);
  return a.isNotEmpty && (a == b || a.contains(b) || b.contains(a));
}

bool _bytesEqual(Uint8List? a, Uint8List? b) {
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

double _round(double value) => double.parse(value.toStringAsFixed(2));

int? parsePreviewCommandRef(String ref) {
  var text = ref.trim();
  if (text.startsWith('c') || text.startsWith('C')) {
    text = text.substring(1);
  }
  if (text.startsWith('#')) text = text.substring(1);
  return int.tryParse(text);
}

String formatPreviewTimecode(double ms) {
  final total = math.max(0, ms).round();
  final minutes = total ~/ 60000;
  final seconds = (total % 60000) / 1000.0;
  return '${minutes.toString().padLeft(2, '0')}:'
      '${seconds.toStringAsFixed(3).padLeft(6, '0')}';
}

Future<Uint8List?> _encodeRgbaPng(Uint8List rgba, int width, int height) async {
  final completer = Completer<ui.Image?>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  if (image == null) return null;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } finally {
    image.dispose();
  }
}

Future<ui.Image?> _decodePng(Uint8List bytes) {
  final completer = Completer<ui.Image?>();
  ui.decodeImageFromList(bytes, completer.complete);
  return completer.future;
}

Future<Uint8List?> _composeContactSheet({
  required List<PreviewFrame> frames,
  required int width,
  required int height,
}) async {
  if (frames.isEmpty) return null;
  const columns = 3;
  final rows = (frames.length / columns).ceil();
  final cellWidth = width / columns;
  final cellHeight = height / rows;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..color = const ui.Color(0xFF101010),
  );
  for (var i = 0; i < frames.length; i++) {
    final frame = frames[i];
    final bytes = frame.pngBytes;
    if (bytes == null) continue;
    final image = await _decodePng(bytes);
    if (image == null) continue;
    final column = i % columns;
    final row = i ~/ columns;
    final left = column * cellWidth;
    final top = row * cellHeight;
    final imageAspect = image.width / image.height;
    final cellAspect = cellWidth / cellHeight;
    var drawWidth = cellWidth;
    var drawHeight = cellHeight;
    if (imageAspect > cellAspect) {
      drawHeight = cellWidth / imageAspect;
    } else {
      drawWidth = cellHeight * imageAspect;
    }
    final destination = ui.Rect.fromLTWH(
      left + (cellWidth - drawWidth) / 2,
      top + (cellHeight - drawHeight) / 2,
      drawWidth,
      drawHeight,
    );
    canvas.drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      destination,
      ui.Paint(),
    );
    image.dispose();
    final label = '${frame.frameId}  ${frame.timecode}  ${frame.beatLabel}'
        .replaceAll(RegExp(r'\s+'), ' ');
    final painter = TextPainter(
      text: TextSpan(
        text: label.length > 46 ? '${label.substring(0, 43)}...' : label,
        style: const TextStyle(
          color: Color(0xFFFFFFFF),
          fontSize: 13,
          height: 1.2,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
      ellipsis: '…',
    )..layout(maxWidth: cellWidth - 12);
    painter.paint(canvas, Offset(left + 6, top + cellHeight - 20));
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

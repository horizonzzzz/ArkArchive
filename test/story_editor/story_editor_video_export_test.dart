import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/story_editor/export_video/audio_timeline_recorder.dart';
import 'package:arknights_story_player/story_editor/export_video/offline_audio_mixer.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_args.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_backend.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_config.dart';
import 'package:arknights_story_player/story_editor/export_video/video_export_dialog.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/story_engine.dart';
import 'package:arknights_story_player/story_player/script.dart';
import 'package:arknights_story_player/story_player/stage_state.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

import '../helpers/memory_cache.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('视频导出文件保护', () {
    late Directory directory;
    late AssetStore store;
    late EditorPreviewResources resources;
    late List<VideoExportPresetTarget> targets;
    final project = EditorProject.create('同名作品').copyWith(
      scenes: const [
        EditorScene('第一幕', [
          StoryBeat('开场', [
            EditCommand('dialogue', {'name': '甲', 'text': '一句话'}),
          ]),
        ]),
      ],
    );
    const unavailable = FfmpegEnvironment(
      executablePath: 'missing-ffmpeg-for-test',
      versionLine: '',
      encoders: {'libx264'},
    );

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('ark-video-output-');
      addTearDown(() => directory.delete(recursive: true));
      store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      resources = EditorPreviewResources(store);
      addTearDown(resources.dispose);
      targets = [
        for (final preset in [
          VideoExportPreset.bilibili1080p,
          VideoExportPreset.compact720pMp4,
        ])
          VideoExportPresetTarget(
            preset: preset,
            config: VideoExportConfig(
              preset: preset,
              width: 320,
              height: 180,
              fps: 10,
              maxDurationSeconds: 0.5,
              includeAudio: false,
            ),
            outputPath: '${directory.path}/${preset.name}.mp4',
          ),
      ];
      for (final target in targets) {
        await File(target.outputPath)
            .writeAsString('旧成片 ${target.preset.name}');
      }
    });

    Future<VideoExportBatchResult> batch(
      FfmpegEnvironment ffmpeg, {
      VideoExportPhase? cancelAt,
      int cancelPreset = 1,
    }) {
      final token = VideoExportCancelToken();
      return DesktopVideoExporter.exportBatch(
        project: project,
        resources: resources,
        store: store,
        settings: const PlaybackSettings(),
        targets: targets,
        outputDirectory: directory.path,
        ffmpeg: ffmpeg,
        sceneIndex: 0,
        beatIndex: 0,
        cancelToken: token,
        onProgress: (progress) {
          if (progress.phase == cancelAt && progress.presetIndex == cancelPreset) {
            token.cancel();
          }
        },
      );
    }

    Future<void> checkOldFiles({int newFiles = 0}) async {
      for (final target in targets) {
        expect(
          await File(target.outputPath).readAsString(),
          '旧成片 ${target.preset.name}',
        );
      }
      expect(await directory.list().length, targets.length + newFiles);
    }

    test('批量导出在预演时取消，保留所有同名旧文件', () async {
      await expectLater(
        batch(unavailable, cancelAt: VideoExportPhase.simulating),
        throwsA(isA<VideoExportCancelledException>()),
      );
      await checkOldFiles();
    });

    test('单文件和批量导出启动编码失败，保留旧文件并清理临时输出', () async {
      await expectLater(batch(unavailable), throwsA(isA<ProcessException>()));
      await checkOldFiles();
      await expectLater(
        DesktopVideoExporter.export(
          project: project,
          resources: resources,
          store: store,
          settings: const PlaybackSettings(),
          config: targets.first.config,
          ffmpeg: unavailable,
          outputPath: targets.first.outputPath,
          sceneIndex: 0,
          beatIndex: 0,
          cancelToken: VideoExportCancelToken(),
        ),
        throwsA(isA<ProcessException>()),
      );
      await checkOldFiles();
    });

    test('有 FFmpeg 时验证渲染中取消和重复批量导出均保护旧成片', () async {
      final ffmpeg = await FfmpegLocator.detect();
      if (ffmpeg == null || !ffmpeg.supportsMp4) {
        markTestSkipped('未安装支持 MP4 的 FFmpeg');
        return;
      }
      await expectLater(
        batch(ffmpeg, cancelAt: VideoExportPhase.renderingFrames),
        throwsA(isA<VideoExportCancelledException>()),
      );
      await checkOldFiles();
      final first = await batch(ffmpeg);
      final second = await batch(ffmpeg);
      final paths = {
        for (final item in [...first.items, ...second.items]) item.outputPath,
      };
      expect(paths, hasLength(4));
      for (final path in paths) {
        expect(await File(path).length(), greaterThan(0));
      }
      await checkOldFiles(newFiles: 4);
    });

    test('取消第二组编码时保留已完成的第一组和两份同名旧文件', () async {
      final ffmpeg = await FfmpegLocator.detect();
      if (ffmpeg == null || !ffmpeg.supportsMp4) {
        markTestSkipped('未安装支持 MP4 的 FFmpeg');
        return;
      }
      final last = targets.last;
      targets.last = VideoExportPresetTarget(
        preset: last.preset,
        config: last.config.copyWith(width: 640, height: 360),
        outputPath: last.outputPath,
      );
      await expectLater(
        batch(
          ffmpeg,
          cancelAt: VideoExportPhase.renderingFrames,
          cancelPreset: 2,
        ),
        throwsA(isA<VideoExportCancelledException>()),
      );
      await checkOldFiles(newFiles: 1);
      final first = File('${directory.path}/${targets.first.preset.name} (1).mp4');
      expect(await first.length(), greaterThan(0));
    });
  }, skip: !isDesktopVideoExportSupported);

  group('StoryEngine 确定性手动步进', () {
    test('manualClock 下按虚拟时间逐帧推进并在静止期保持 visualRevision 稳定', () async {
      final script = StoryScript.parse('''
[HEADER(is_autoable=false)]
[name="阿米娅"]第一句台词。
[delay(time=0.5)]
[theater(mode=true)]
[theater(mode=false)]
[name="博士"]第二句台词。
''');
      final engine = StoryEngine(
        script,
        manualClock: true,
        randomSeed: 42,
        typingInterval: const Duration(milliseconds: 40),
        autoWaitSeconds: 1.0,
      );
      addTearDown(engine.dispose);

      expect(engine.hasActiveTicker, isFalse);
      engine.setAutoMode('button_auto');
      expect(engine.autoMode, 'button_auto');

      await engine.start();
      expect(engine.state.speaker, '阿米娅');
      expect(engine.state.dialogueVisible, isTrue);

      // 推进至打字完毕后的阅读停顿期，验证静止帧期间 visualRevision 不再递增。
      var elapsedMs = 0;
      var staticFrames = 0;
      var lastRev = engine.visualRevision;
      for (var i = 0; i < 300 && !engine.finished; i++) {
        elapsedMs += 33;
        await engine.stepFrame(Duration(milliseconds: elapsedMs));
        if (engine.visualRevision == lastRev) {
          staticFrames++;
        } else {
          lastRev = engine.visualRevision;
        }
      }

      // 即使脚本含 is_autoable=false 与 theater(mode=false)，离线步进也能顺利走完。
      expect(engine.finished, isTrue);
      expect(staticFrames, greaterThan(10));
      expect(engine.state.history.length, 2);
      expect(engine.state.history.last.text, '第二句台词。');
    });

    test('ExportFrameDriver 按分支选择停留高亮并进入目标分支', () async {
      final script = StoryScript.parse('''
[Decision(options="走路线A;走路线B", values="1;2")]
[Predicate(references="1")]
[name="甲"]分支A内容
[Predicate(references="2")]
[name="乙"]分支B内容
[Predicate(references="1;2")]
[name="丙"]汇合台词
''');
      final decisions = collectStoryDecisions(script);
      expect(decisions.length, 1);
      expect(decisions.first.choices.length, 2);

      final engine = StoryEngine(
        script,
        manualClock: true,
        randomSeed: 7,
        typingInterval: const Duration(milliseconds: 20),
        autoWaitSeconds: 0.4,
      );
      addTearDown(engine.dispose);

      final config = VideoExportConfig(
        fps: 10,
        showChoicesUi: true,
        choiceHoldSeconds: 0.6,
        tailHoldSeconds: 0.3,
        choiceSelections: {decisions.first.commandIndex: '2'},
      );
      final driver = ExportFrameDriver(
        engine: engine,
        config: config,
        startCommandIndex: 0,
      );

      await driver.initialize();
      var sawChoiceHighlight = false;
      var sawTailFade = false;
      while (await driver.stepNextFrame()) {
        if (driver.highlightedChoiceValue == '2') {
          sawChoiceHighlight = true;
        }
        if (driver.fadeOutAlpha > 0) {
          sawTailFade = true;
        }
      }

      expect(sawChoiceHighlight, isTrue);
      expect(sawTailFade, isTrue);
      expect(engine.finished, isTrue);
      expect(engine.state.history.map((e) => e.text), ['分支B内容', '汇合台词']);
    });

    test('开场含阻塞 Delay/Blocker 及分支后阻塞指令时绝不死锁且无真实挂钟等待', () async {
      final script = StoryScript.parse('''
[HEADER(key="title_test", is_skippable=true, fit_mode="BLACK_MASK")]
[Blocker(a=1, r=0, g=0, b=0, fadetime=0, block=true)]
[Delay(time=1)]
[Blocker(a=0, r=0, g=0, b=0, fadetime=1.5, block=true)]
[name="???"]今天天气真好呀，要是能去露营就好了。
[Decision(options="去露营;不去", values="1;2")]
[Predicate(references="1")]
[Delay(time=0.8)]
[curtain(direction=0, fillfrom=0, fillto=0.5, fadetime=0.3, delay=0.2, block=true)]
[charslot(slot="m", name="char_002_amiya_1")]
[characteraction(name="middle", type="shake", power=10, times=3, duration=0.4, block=true)]
[name="???"]那就出发吧！
[Predicate(references="1;2")]
[Delay(time=0.5)]
''');
      final engine = StoryEngine(
        script,
        manualClock: true,
        randomSeed: 99,
        typingInterval: const Duration(milliseconds: 40),
        autoWaitSeconds: 1.0,
      );
      addTearDown(engine.dispose);

      final driver = ExportFrameDriver(
        engine: engine,
        config: const VideoExportConfig(
          fps: 30,
          showChoicesUi: true,
          choiceHoldSeconds: 0.5,
          tailHoldSeconds: 0.3,
        ),
        startCommandIndex: 0,
      );

      final wallClock = Stopwatch()..start();
      await driver.initialize();
      while (await driver.stepNextFrame()) {}
      wallClock.stop();

      expect(engine.finished, isTrue);
      expect(driver.truncatedByLimit, isFalse);
      expect(driver.frameIndex, greaterThan(150));
      // 脚本虚拟时长 > 6 秒；确定性步进完全不依赖真实挂钟，应在 2 秒内跑完。
      expect(wallClock.elapsedMilliseconds, lessThan(2000));
      expect(engine.state.history.map((e) => e.text), [
        '今天天气真好呀，要是能去露营就好了。',
        '那就出发吧！',
      ]);
    });

    test('startCommandIndex > 0（当前分镜导出）可正确重建前置状态并处理阻塞指令', () async {
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '分镜导出测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('前置分镜', [
              EditCommand('background', {'image': 'bg_room'}),
              EditCommand('dialogue', {'name': '博士', 'text': '前置对白，不应重复录制。'}),
            ]),
            StoryBeat('目标分镜', [
              EditCommand('delay', {'time': '0.4'}),
              EditCommand('blocker', {
                'a': '0',
                'r': '0',
                'g': '0',
                'b': '0',
                'fadetime': '0.3',
                'block': 'true',
              }),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '仅导出当前分镜的对白。'}),
            ]),
            StoryBeat('后续分镜', [
              EditCommand('dialogue', {'name': '凯尔希', 'text': '后续对白，应被截断。'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      final compiled = project.compile();
      final range = resolveExportRange(
        project,
        compiled,
        VideoExportScope.currentBeat,
        sceneIndex: 0,
        beatIndex: 1,
      );
      expect(range.start, greaterThan(0));
      expect(range.end, lessThan(compiled.script.commands.length));

      final clippedScript = StoryScript(
        compiled.script.commands.sublist(0, range.end),
      );
      final engine = StoryEngine(
        clippedScript,
        manualClock: true,
        randomSeed: 11,
        typingInterval: const Duration(milliseconds: 20),
        autoWaitSeconds: 0.4,
      );
      addTearDown(engine.dispose);

      final driver = ExportFrameDriver(
        engine: engine,
        config: const VideoExportConfig(
          scope: VideoExportScope.currentBeat,
          fps: 20,
          tailHoldSeconds: 0.2,
        ),
        startCommandIndex: range.start,
      );

      await driver.initialize();
      expect(engine.state.backgrounds.map((b) => b.key), contains('bg_room'));
      while (await driver.stepNextFrame()) {}

      expect(engine.finished, isTrue);
      expect(driver.truncatedByLimit, isFalse);
      expect(engine.state.history.map((e) => e.text), contains('仅导出当前分镜的对白。'));
      expect(
        engine.state.history.map((e) => e.text),
        isNot(contains('后续对白，应被截断。')),
      );
    });

    test('Android 预设列表仅保留适配移动端的 MP4 档位', () {
      final androidPresets = VideoExportPresetSpec.availableFor(
        isAndroid: true,
      );
      expect(androidPresets, isNotEmpty);
      expect(
        androidPresets.every((p) => p.format == VideoExportFormat.mp4),
        isTrue,
      );
      expect(
        androidPresets.any((p) => p.preset == VideoExportPreset.bilibili2k),
        isFalse,
      );
    });
  });

  group('AudioTimelineRecorder 与 OfflineAudioMixer', () {
    test('AudioTimelineRecorder.execute 正确解析全部 6 类音频指令与通道回退规则', () async {
      final catalog = MediaCatalog(
        variables: const {
          'bgm_intro': 'sound_beta_2/music/bgm_intro',
          'bgm_loop': 'sound_beta_2/music/bgm_loop',
          'sfx_hit': 'sound_beta_2/general/sfx_hit',
        },
        characters: const {},
        backgroundPpu: const {},
      );
      var clock = 0.0;
      final warnings = <String>[];
      final recorder = AudioTimelineRecorder(
        catalog: catalog,
        nowSeconds: () => clock,
        onWarning: warnings.add,
      );

      final commands = StoryScript.parse(r'''
[playmusic(intro="$bgm_intro", key="$bgm_loop", crossfade=0.8, delay=0.2, volume=0.7)]
[musicvolume(volume=0.35, fadetime=1.2)]
[playsound(key="$sfx_hit", channel="fx1", loop=true, delay=0.1, volume=0.9)]
[playsound(key="$sfx_hit", volume=0.6)]
[soundvolume(channel="fx1", volume=0.4, fadetime=0.5)]
[stopsound(channel="fx1", fadetime=0.3)]
[stopmusic(fadetime=1.5)]
[playsound(key="$missing_sfx")]
''').commands;

      for (final cmd in commands) {
        await recorder.execute(cmd);
        clock += 0.5;
      }

      expect(warnings.length, 1);
      expect(warnings.first, contains(r'$missing_sfx'));
      expect(recorder.events.length, 7);

      // 1. playmusic：强制 music 通道与循环，解析 intro/key/crossfade/delay/volume。
      final playMusic = recorder.events[0];
      expect(playMusic.action, RecordedAudioAction.play);
      expect(playMusic.isMusic, isTrue);
      expect(playMusic.channel, 'music');
      expect(playMusic.loop, isTrue);
      expect(playMusic.introUri, isNotNull);
      expect(playMusic.keyUri, isNotNull);
      expect(playMusic.fadeSeconds, closeTo(0.8, 1e-6));
      expect(playMusic.delaySeconds, closeTo(0.2, 1e-6));
      expect(playMusic.volume, closeTo(0.7, 1e-6));

      // 2. musicvolume
      final musicVol = recorder.events[1];
      expect(musicVol.action, RecordedAudioAction.volume);
      expect(musicVol.channel, 'music');
      expect(musicVol.volume, closeTo(0.35, 1e-6));
      expect(musicVol.fadeSeconds, closeTo(1.2, 1e-6));

      // 3. playsound（显式 channel + loop）
      final sfxCh = recorder.events[2];
      expect(sfxCh.action, RecordedAudioAction.play);
      expect(sfxCh.isMusic, isFalse);
      expect(sfxCh.channel, 'fx1');
      expect(sfxCh.loop, isTrue);
      expect(sfxCh.delaySeconds, closeTo(0.1, 1e-6));

      // 4. playsound（未传 channel 时回退为 key）
      final sfxFallback = recorder.events[3];
      expect(sfxFallback.channel, r'$sfx_hit');
      expect(sfxFallback.loop, isFalse);
      expect(sfxFallback.volume, closeTo(0.6, 1e-6));

      // 5. soundvolume & 6. stopsound & 7. stopmusic
      expect(recorder.events[4].action, RecordedAudioAction.volume);
      expect(recorder.events[4].channel, 'fx1');
      expect(recorder.events[5].action, RecordedAudioAction.stop);
      expect(recorder.events[5].channel, 'fx1');
      expect(recorder.events[5].fadeSeconds, closeTo(0.3, 1e-6));
      expect(recorder.events[6].action, RecordedAudioAction.stop);
      expect(recorder.events[6].channel, 'music');
      expect(recorder.events[6].fadeSeconds, closeTo(1.5, 1e-6));

      expect(recorder.referencedUris.length, 3);

      // rebuildBefore 前调用 stop() 应清空记录。
      await recorder.stop();
      expect(recorder.events, isEmpty);
    });

    test('精确衔接 intro -> loop 并按音量包络混音输出合法 WAV', () async {
      const sr = 1000;
      final introUri = Uri.parse('https://example.invalid/intro.mp3');
      final loopUri = Uri.parse('https://example.invalid/loop.mp3');

      // intro 持续 0.2s（全为 +0.4），loop 持续 0.2s（全为 -0.4）。
      final introPcm = Float32List(400)..fillRange(0, 400, 0.4);
      final loopPcm = Float32List(400)..fillRange(0, 400, -0.4);

      final events = [
        RecordedAudioEvent(
          timeSeconds: 0.0,
          action: RecordedAudioAction.play,
          channel: 'music',
          isMusic: true,
          introUri: introUri,
          keyUri: loopUri,
          loop: true,
          fadeSeconds: 0.0,
          volume: 1.0,
        ),
        const RecordedAudioEvent(
          timeSeconds: 0.5,
          action: RecordedAudioAction.volume,
          channel: 'music',
          isMusic: true,
          fadeSeconds: 0.2,
          volume: 0.5,
        ),
      ];

      final pcm16 = OfflineAudioMixer.mixToInt16Pcm(
        events: events,
        decodedStereoPcm: {introUri: introPcm, loopUri: loopPcm},
        totalDurationSeconds: 1.0,
        sampleRate: sr,
        masterVolume: 1.0,
        bgmVolume: 1.0,
        sfxVolume: 1.0,
        tailFadeOutSeconds: 0.0,
      );

      // 0.1s 处于 intro 段（正值约 0.4 * 32767）。
      expect(pcm16[100 * 2], closeTo((0.4 * 32767).round(), 10));
      // 0.25s 处于 loop 段（负值约 -0.4 * 32767）。
      expect(pcm16[250 * 2], closeTo((-0.4 * 32767).round(), 10));
      // 0.6s 处于 0.5..0.7 线性降音量中点（增益 0.75 → -0.3 * 32767）。
      expect(pcm16[600 * 2], closeTo((-0.3 * 32767).round(), 25));
      // 0.8s 降音完成（增益 0.5 → -0.2 * 32767）。
      expect(pcm16[800 * 2], closeTo((-0.2 * 32767).round(), 15));

      final wav = OfflineAudioMixer.encodeWav16(pcm16, sampleRate: sr);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(wav.sublist(36, 40)), 'data');
      expect(wav.length, 44 + pcm16.length * 2);
    });

    test('延迟期间被同通道 stopsound 取消的音效不会发声，且过载会被软限幅保护', () {
      const sr = 1000;
      final sfxA = Uri.parse('https://example.invalid/a.wav');
      final sfxB = Uri.parse('https://example.invalid/b.wav');
      final pcmA = Float32List(600)..fillRange(0, 600, 0.9);
      final pcmB = Float32List(600)..fillRange(0, 600, 0.9);

      final events = [
        // 延迟 0.3s 播放，但在 0.1s 即被停止，不应有声音。
        RecordedAudioEvent(
          timeSeconds: 0.0,
          action: RecordedAudioAction.play,
          channel: 'cancelled',
          isMusic: false,
          keyUri: sfxA,
          delaySeconds: 0.3,
          volume: 1.0,
        ),
        const RecordedAudioEvent(
          timeSeconds: 0.1,
          action: RecordedAudioAction.stop,
          channel: 'cancelled',
          isMusic: false,
          fadeSeconds: 0.0,
        ),
        // 双通道叠加 0.9 + 0.9 = 1.8，验证软限幅后不溢出 32767。
        RecordedAudioEvent(
          timeSeconds: 0.0,
          action: RecordedAudioAction.play,
          channel: 'ch1',
          isMusic: false,
          keyUri: sfxA,
          volume: 1.0,
        ),
        RecordedAudioEvent(
          timeSeconds: 0.0,
          action: RecordedAudioAction.play,
          channel: 'ch2',
          isMusic: false,
          keyUri: sfxB,
          volume: 1.0,
        ),
      ];

      final pcm16 = OfflineAudioMixer.mixToInt16Pcm(
        events: events,
        decodedStereoPcm: {sfxA: pcmA, sfxB: pcmB},
        totalDurationSeconds: 0.5,
        sampleRate: sr,
        masterVolume: 1.0,
        bgmVolume: 1.0,
        sfxVolume: 1.0,
        tailFadeOutSeconds: 0.0,
      );

      // 在 0.05s 处两路叠加，经软限幅应位于 (0.92..1.0) * 32767 之间且无溢出。
      expect(pcm16[50 * 2], greaterThan((0.95 * 32767).round()));
      expect(pcm16[50 * 2], lessThanOrEqualTo(32767));
      // 在 0.35s 处 ch1/ch2（0.3s 长）已结束，被取消的通道未起播，应为静音。
      expect(pcm16[350 * 2], 0);
    });
  });

  group('导出配置、参数构造与设置持久化', () {
    test('MP4 与 WebM 的 FFmpeg 参数满足平台兼容规范', () {
      final mp4Config = VideoExportConfig.fromPreset(
        VideoExportPreset.bilibili2k,
      );
      final mp4Args = buildFfmpegEncodeArgs(
        config: mp4Config,
        videoEncoder: 'libx264',
        outputPath: 'out.mp4',
        audioWavPath: 'mix.wav',
      );
      expect(mp4Args, containsAllInOrder(['-video_size', '2560x1440']));
      expect(mp4Args, containsAllInOrder(['-pix_fmt', 'yuv420p']));
      expect(mp4Args, containsAllInOrder(['-colorspace', 'bt709']));
      expect(mp4Args, containsAllInOrder(['-movflags', '+faststart']));
      expect(mp4Args, containsAllInOrder(['-c:a', 'aac', '-b:a', '192k']));
      expect(mp4Args, contains('-af'));

      final webmConfig = VideoExportConfig.fromPreset(
        VideoExportPreset.webm720p,
      ).copyWith(normalizeLoudness: false);
      final webmArgs = buildFfmpegEncodeArgs(
        config: webmConfig,
        videoEncoder: 'libvpx-vp9',
        outputPath: 'out.webm',
        audioWavPath: 'mix.wav',
      );
      expect(webmArgs, containsAllInOrder(['-c:v', 'libvpx-vp9']));
      expect(webmArgs, containsAllInOrder(['-c:a', 'libopus']));
      expect(webmArgs, isNot(contains('-af')));
    });

    test('PlaybackSettings 持久化 editorFfmpegPath 且兼容旧 JSON', () {
      final legacy = PlaybackSettings.fromJson(const {'master': 0.7});
      expect(legacy.editorFfmpegPath, '');

      final updated = legacy.copyWith(
        editorFfmpegPath: ' C:/tools/ffmpeg.exe ',
      );
      final decoded = PlaybackSettings.fromJson(updated.toJson());
      expect(decoded.editorFfmpegPath, 'C:/tools/ffmpeg.exe');
    });

    test('resolveExportRange 正确切分整部作品、当前幕与当前分镜', () {
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '测试作品',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜1', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
            StoryBeat('分镜2', [
              EditCommand('dialogue', {'name': '乙', 'text': '二'}),
            ]),
          ]),
          EditorScene('第二幕', [
            StoryBeat('分镜3', [
              EditCommand('dialogue', {'name': '丙', 'text': '三'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      final compiled = project.compile();

      final full = resolveExportRange(
        project,
        compiled,
        VideoExportScope.full,
        sceneIndex: 0,
        beatIndex: 0,
      );
      expect((full.start, full.end), (0, 3));

      final scene1 = resolveExportRange(
        project,
        compiled,
        VideoExportScope.currentScene,
        sceneIndex: 1,
        beatIndex: 0,
      );
      expect((scene1.start, scene1.end), (2, 3));
      expect(scene1.subtitle, '第二幕');

      final beat1 = resolveExportRange(
        project,
        compiled,
        VideoExportScope.currentBeat,
        sceneIndex: 0,
        beatIndex: 1,
      );
      expect((beat1.start, beat1.end), (1, 2));
    });
  });

  group('FfmpegInstallCatalog 与 FfmpegInstaller 应用内一键安装', () {
    test('按主机操作系统与 Dart 运行时架构解析正确静态包并构造代理多源列表', () {
      expect(
        FfmpegInstallCatalog.parseDartRuntimeArch(
          '3.13.7 (stable) on "windows_x64"',
        ),
        'x64',
      );
      expect(
        FfmpegInstallCatalog.parseDartRuntimeArch(
          '3.13.7 (stable) on "macos_arm64"',
        ),
        'arm64',
      );
      expect(
        FfmpegInstallCatalog.resolveForHost(
          os: 'windows',
          arch: 'arm64',
        )?.assetName,
        'ffmpeg-win32-x64.gz',
      );
      expect(
        FfmpegInstallCatalog.resolveForHost(
          os: 'macos',
          arch: 'arm64',
        )?.assetName,
        'ffmpeg-darwin-arm64.gz',
      );
      expect(
        FfmpegInstallCatalog.resolveForHost(
          os: 'macos',
          arch: 'x86_64',
        )?.assetName,
        'ffmpeg-darwin-x64.gz',
      );
      expect(
        FfmpegInstallCatalog.resolveForHost(
          os: 'linux',
          arch: 'aarch64',
        )?.assetName,
        'ffmpeg-linux-arm64.gz',
      );
      expect(
        FfmpegInstallCatalog.resolveForHost(os: 'android', arch: 'arm64'),
        isNull,
      );

      final sources = FfmpegInstallCatalog.candidateSources(
        FfmpegInstallCatalog.windowsX64,
      );
      expect(sources.length, greaterThan(1));
      expect(sources.last, FfmpegInstallCatalog.windowsX64.downloadUri);
    });

    test('支持代理失败与 SHA-256 篡改自动切换线路，流式解压校验并落盘探活', () async {
      final rawPayload = Uint8List.fromList(
        List<int>.generate(4096, (i) => (i * 31 + 7) & 0xFF),
      );
      final gzPayload = Uint8List.fromList(gzip.encode(rawPayload));
      final archiveSha = crypto.sha256.convert(gzPayload).toString();
      final binarySha = crypto.sha256.convert(rawPayload).toString();

      final spec = FfmpegInstallSpec(
        os: 'windows',
        arch: 'x64',
        assetName: 'ffmpeg-test.gz',
        downloadUri: Uri.parse(
          'https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-test.gz',
        ),
        archiveSha256: archiveSha,
        binarySha256: binarySha,
        estimatedBytes: gzPayload.length,
        executableName: 'ffmpeg_test.bin',
        displayLabel: '测试包',
      );

      final requestedHosts = <String>[];
      var attempt = 0;
      final mockClient = MockClient.streaming((request, _) async {
        attempt++;
        requestedHosts.add(request.url.host);
        if (attempt == 1) {
          // 模拟首个公开代理返回 HTTP 502。
          return http.StreamedResponse(const Stream.empty(), 502);
        }
        if (attempt == 2) {
          // 模拟次级代理返回被篡改的内容，触发 SHA-256 校验失败自动切源。
          return http.StreamedResponse(
            Stream.value(Uint8List.fromList([1, 2, 3, 4])),
            200,
            contentLength: 4,
          );
        }
        return http.StreamedResponse(
          Stream.fromIterable([
            gzPayload.sublist(0, gzPayload.length ~/ 2),
            gzPayload.sublist(gzPayload.length ~/ 2),
          ]),
          200,
          contentLength: gzPayload.length,
        );
      });

      final tempDir = await Directory.systemTemp.createTemp(
        'arkarchive-ffmpeg-install-test-',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final phases = <FfmpegInstallPhase>[];
      final env = await FfmpegInstaller.install(
        client: mockClient,
        installDirOverride: tempDir,
        specOverride: spec,
        onProgress: (p) => phases.add(p.phase),
        probeOverride: (path) async => FfmpegEnvironment(
          executablePath: path,
          versionLine: 'ffmpeg version 6.1.1-test',
          encoders: const {'libx264', 'aac', 'libvpx-vp9', 'libopus'},
        ),
      );

      expect(attempt, 3);
      expect(requestedHosts.length, 3);
      expect(env.supportsMp4, isTrue);
      expect(env.supportsWebm, isTrue);
      expect(phases, contains(FfmpegInstallPhase.downloading));
      expect(phases, contains(FfmpegInstallPhase.verifying));
      expect(phases, contains(FfmpegInstallPhase.extracting));
      expect(phases, contains(FfmpegInstallPhase.completed));

      final installedFile = File(env.executablePath);
      expect(await installedFile.exists(), isTrue);
      expect(await installedFile.readAsBytes(), rawPayload);
      // 确认无残留 .part 临时文件。
      final leftoverParts = tempDir
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftoverParts, isEmpty);
    });

    test('下载中途取消立即抛出 FfmpegInstallCancelledException 并清理临时文件', () async {
      final token = VideoExportCancelToken();
      final spec = FfmpegInstallSpec(
        os: 'windows',
        arch: 'x64',
        assetName: 'ffmpeg-cancel.gz',
        downloadUri: Uri.parse('https://example.invalid/ffmpeg-cancel.gz'),
        archiveSha256: '',
        binarySha256: '',
        estimatedBytes: 1024 * 1024,
        executableName: 'ffmpeg_cancel.bin',
        displayLabel: '测试取消',
      );

      final mockClient = MockClient.streaming((request, _) async {
        final controller = StreamController<List<int>>();
        controller.add(Uint8List(1024));
        scheduleMicrotask(() {
          token.cancel();
          controller.add(Uint8List(1024));
        });
        return http.StreamedResponse(
          controller.stream,
          200,
          contentLength: 1024 * 1024,
        );
      });

      final tempDir = await Directory.systemTemp.createTemp(
        'arkarchive-ffmpeg-cancel-test-',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await expectLater(
        () => FfmpegInstaller.install(
          cancelToken: token,
          client: mockClient,
          installDirOverride: tempDir,
          specOverride: spec,
        ),
        throwsA(isA<FfmpegInstallCancelledException>()),
      );

      expect(tempDir.listSync(), isEmpty);
    });
  });

  group('StageFramePainter 离屏帧渲染与真实 FFmpeg 封装', () {
    testWidgets('可离屏渲染横屏与竖屏 RGBA 帧，并在本机有 FFmpeg 时编码合法 MP4 与 WebM', (
      tester,
    ) async {
      final catalog = MediaCatalog(
        variables: const {},
        characters: const {},
        backgroundPpu: const {},
      );
      final state = StageState()
        ..speaker = '阿米娅'
        ..text = '博士，欢迎回到罗德岛。'
        ..revealed = 10
        ..dialogueVisible = true;
      final painter = StageFramePainter(
        catalog: catalog,
        textures: const {},
        fontFamily: 'ArchiveSans',
      );

      late Uint8List landscapeRgba;
      late Uint8List portraitRgba;
      await tester.runAsync(() async {
        landscapeRgba = await painter.renderFrameRgba(
          state: state,
          width: 320,
          height: 180,
          layout: VideoCanvasLayout.landscape16x9,
          showFanmadeNotice: true,
        );
        portraitRgba = await painter.renderFrameRgba(
          state: state,
          width: 180,
          height: 320,
          layout: VideoCanvasLayout.portrait9x16,
          headerTitle: '测试作品',
          headerSubtitle: '第一幕',
          showFanmadeNotice: true,
        );
      });

      expect(landscapeRgba.length, 320 * 180 * 4);
      expect(portraitRgba.length, 180 * 320 * 4);

      // 若当前测试机安装了 FFmpeg，执行真实 MP4 + WebM 端到端管道编码烟测。
      final ffmpeg = await tester.runAsync(() => FfmpegLocator.detect());
      if (ffmpeg == null) return;

      await tester.runAsync(() async {
        final tempDir = await Directory.systemTemp.createTemp(
          'arkarchive-video-test-',
        );
        try {
          // 生成 0.5 秒 440Hz 正弦波 WAV 作为混音测试输入。
          const sr = 48000;
          const frames = 24000;
          final sine = Int16List(frames * 2);
          for (var i = 0; i < frames; i++) {
            final v = (math.sin(2 * math.pi * 440 * i / sr) * 8000).round();
            sine[i * 2] = v;
            sine[i * 2 + 1] = v;
          }
          final wavFile = File('${tempDir.path}/tone.wav');
          await wavFile.writeAsBytes(
            OfflineAudioMixer.encodeWav16(sine, sampleRate: sr),
          );

          Future<void> runEncode(VideoExportConfig cfg, String fileName) async {
            final encoder = ffmpeg.selectVideoEncoder(cfg);
            if (encoder == null) return;
            final outPath = '${tempDir.path}/$fileName';
            final args = buildFfmpegEncodeArgs(
              config: cfg,
              videoEncoder: encoder,
              outputPath: outPath,
              audioWavPath: wavFile.path,
            );
            final proc = await Process.start(
              ffmpeg.executablePath,
              args,
              runInShell: false,
            );
            final errBuf = StringBuffer();
            final errFuture = proc.stderr
                .transform(const SystemEncoding().decoder)
                .listen(errBuf.write)
                .asFuture<void>();
            final outFuture = proc.stdout.drain<void>();
            proc.stdin.done.catchError((Object _) {});
            for (var f = 0; f < 15; f++) {
              proc.stdin.add(landscapeRgba);
            }
            try {
              await proc.stdin.flush();
              await proc.stdin.close();
            } catch (_) {}
            final code = await proc.exitCode;
            await Future.wait([errFuture, outFuture]);
            expect(
              code,
              0,
              reason:
                  'FFmpeg(${ffmpeg.executablePath}) failed with args=$args\nstderr: $errBuf',
            );
            final outFile = File(outPath);
            expect(await outFile.exists(), isTrue);
            expect(await outFile.length(), greaterThan(1024));
          }

          if (ffmpeg.supportsMp4) {
            await runEncode(
              const VideoExportConfig(
                format: VideoExportFormat.mp4,
                width: 320,
                height: 180,
                fps: 30,
                crf: 23,
                normalizeLoudness: false,
              ),
              'sample.mp4',
            );
          }
          if (ffmpeg.supportsWebm) {
            await runEncode(
              const VideoExportConfig(
                format: VideoExportFormat.webm,
                width: 320,
                height: 180,
                fps: 30,
                crf: 32,
                normalizeLoudness: false,
              ),
              'sample.webm',
            );
          }
        } finally {
          await tempDir.delete(recursive: true);
        }
      });
    });
  });

  group('S-13 视频导出配置体验与告警', () {
    test('buildDecisionContexts 正确提取所属幕名与 ≤20 字台词摘要', () {
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '分支语境测试',
        scenes: const [
          EditorScene('序幕 · 唤醒', [
            StoryBeat('开场', [
              EditCommand('decision', {
                'options': '立即出发;再等片刻',
                'values': '1;2',
              }),
              EditCommand('dialogue', {
                'name': '阿米娅',
                'text': '<color=#ffffff>{@nickname}</color>，我们必须立刻前往切尔诺伯格核心区营救同伴。',
              }),
              EditCommand('decision', {
                'options': '支援左翼;支援右翼',
                'values': '1;2',
              }),
            ]),
          ]),
          EditorScene('第 2 幕 · 切尔诺伯格', [
            StoryBeat('交锋', [
              EditCommand('dialogue', {'name': '凯尔希', 'text': '准备好了吗？'}),
              EditCommand('decision', {'options': '开始行动;撤退', 'values': '1;2'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      final compiled = project.compile();
      final decisions = collectStoryDecisions(compiled.script, doctorName: '陈');
      final contexts = buildDecisionContexts(
        project: project,
        compiled: compiled,
        decisions: decisions,
        doctorName: '陈',
      );

      expect(decisions.length, 3);
      final first = contexts[decisions[0].commandIndex]!;
      expect(first.sceneTitle, '序幕 · 唤醒');
      expect(first.precedingDialogue, isNull);
      expect(first.label, '序幕 · 唤醒 · 开场分支');

      final second = contexts[decisions[1].commandIndex]!;
      expect(second.sceneTitle, '序幕 · 唤醒');
      expect(second.precedingDialogue, isNotNull);
      expect(second.precedingDialogue!, startsWith('陈，'));
      expect(second.precedingDialogue!.contains('<color'), isFalse);
      expect(second.precedingDialogue!.runes.length, lessThanOrEqualTo(20));
      expect(second.precedingDialogue!, endsWith('…'));

      final third = contexts[decisions[2].commandIndex]!;
      expect(third.sceneTitle, '第 2 幕 · 切尔诺伯格');
      expect(third.precedingDialogue, '准备好了吗？');
      expect(third.label, '第 2 幕 · 切尔诺伯格 · 准备好了吗？');
    });

    test('resolveCrfForFormat 保留区间内定制值，仅越界时调整并标记', () {
      // MP4 -> WebM：定制 22 在 WebM [20, 38] 内，保留不覆盖。
      final keepWebm = resolveCrfForFormat(22, VideoExportFormat.webm);
      expect(keepWebm.crf, 22);
      expect(keepWebm.adjusted, isFalse);

      // MP4 -> WebM：18 低于 WebM 下限 20，调整为推荐值 28。
      final adjustWebm = resolveCrfForFormat(18, VideoExportFormat.webm);
      expect(adjustWebm.crf, 28);
      expect(adjustWebm.adjusted, isTrue);

      // WebM -> MP4：定制 25 在 MP4 [14, 28] 内，保留不覆盖。
      final keepMp4 = resolveCrfForFormat(25, VideoExportFormat.mp4);
      expect(keepMp4.crf, 25);
      expect(keepMp4.adjusted, isFalse);

      // WebM -> MP4：32 高于 MP4 上限 28，调整为推荐值 18。
      final adjustMp4 = resolveCrfForFormat(32, VideoExportFormat.mp4);
      expect(adjustMp4.crf, 18);
      expect(adjustMp4.adjusted, isTrue);
    });

    test('VideoExportPacing 三档匹配与 VideoExportConfig 独立音量透传', () {
      expect(VideoExportPacing.match(60, 2.5), VideoExportPacing.relaxed);
      expect(VideoExportPacing.match(40, 1.8), VideoExportPacing.standard);
      expect(VideoExportPacing.match(25, 1.2), VideoExportPacing.compact);
      expect(VideoExportPacing.match(35, 2.0), isNull);

      final cfg = VideoExportConfig.fromPreset(
        VideoExportPreset.bilibili1080p,
        masterVolume: 0.5,
        bgmVolume: 0.3,
        sfxVolume: 0.9,
      );
      expect(cfg.masterVolume, 0.5);
      expect(cfg.bgmVolume, 0.3);
      expect(cfg.sfxVolume, 0.9);
      final copied = cfg.copyWith(bgmVolume: 0.65);
      expect(copied.masterVolume, 0.5);
      expect(copied.bgmVolume, 0.65);
      expect(copied.sfxVolume, 0.9);
    });

    test('空音频字节会写入 warnings 并跳过解码', () async {
      final store = _EmptyAudioAssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '空音频告警测试',
        scenes: const [],
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      final warnings = <String>[];
      final uri = Uri.parse('https://example.invalid/empty_bgm.mp3');
      final bytes = await DesktopVideoExporter.resolveAudioBytesForExport(
        uri: uri,
        localByUri: const {},
        project: project,
        store: store,
        onWarning: warnings.add,
      );
      expect(bytes, isNull);
      expect(warnings.length, 1);
      expect(warnings.first, contains('音频素材为空'));
      expect(warnings.first, contains('empty_bgm.mp3'));
    });

    test('describeFfmpegInstallFailure 按错误特征给出中文排障建议', () {
      expect(
        describeFfmpegInstallFailure('下载连接超时'),
        contains('下载超时'),
      );
      expect(
        describeFfmpegInstallFailure('SHA-256 校验不一致'),
        contains('完整性校验失败'),
      );
      expect(
        describeFfmpegInstallFailure('HTTP 502 Bad Gateway'),
        contains('网络连接失败'),
      );
      expect(
        describeFfmpegInstallFailure('Permission denied'),
        contains('权限不足'),
      );
    });

    testWidgets(
      'VideoExportDialog 展示范围名、60fps提示、独立音量、节奏档位、CRF保留、分支语境与折叠',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final store = AssetStore(
          cache: MemoryCache(),
          client: MockClient(
            (_) async => http.Response.bytes(Uint8List(0), 200),
          ),
        );
        addTearDown(store.close);
        const initialSettings = PlaybackSettings(
          master: 0.6,
          bgm: 0.4,
          sfx: 0.9,
          typingMs: 40,
          autoDelay: 1.8,
        );
        await store.setPlaybackSettings(initialSettings);

        final resources = EditorPreviewResources(store);

        // 构造 12 处分支跨 2 幕，验证 >10 处时按幕分组折叠。
        final scene1Commands = <EditCommand>[];
        for (var i = 0; i < 6; i++) {
          scene1Commands.add(
            EditCommand('dialogue', {'name': '阿米娅', 'text': '第一幕分支前对白$i'}),
          );
          scene1Commands.add(
            EditCommand('decision', {
              'options': '路线A$i;路线B$i',
              'values': '1;2',
            }),
          );
        }
        final scene2Commands = <EditCommand>[];
        for (var i = 0; i < 6; i++) {
          scene2Commands.add(
            EditCommand('dialogue', {'name': '凯尔希', 'text': '第二幕分支前对白$i'}),
          );
          scene2Commands.add(
            EditCommand('decision', {
              'options': '方案X$i;方案Y$i',
              'values': '1;2',
            }),
          );
        }

        final project = EditorProject(
          id: '0123456789abcdef0123456789abcdef',
          title: '多分支导出测试',
          scenes: [
            EditorScene('第 1 幕 · 黎明', [
              StoryBeat('分镜甲', scene1Commands),
            ]),
            EditorScene('第 2 幕 · 切尔诺伯格', [
              StoryBeat('分镜乙', scene2Commands),
            ]),
          ],
          updatedAt: DateTime.utc(2026, 1, 1),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VideoExportDialog(
                project: project,
                resources: resources,
                store: store,
                settings: initialSettings,
                sceneIndex: 1,
                beatIndex: 0,
                autoDetectFfmpeg: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 范围与 60fps 标注透明化。
        expect(find.text('整部作品：多分支导出测试（共 2 幕）'), findsOneWidget);
        expect(find.text('60 fps 渲染耗时约 ×2'), findsOneWidget);

        await tester.tap(find.text('当前幕'));
        await tester.pumpAndSettle();
        expect(find.text('当前幕：第 2 幕 · 切尔诺伯格'), findsOneWidget);

        await tester.tap(find.text('当前分镜'));
        await tester.pumpAndSettle();
        expect(find.text('当前分镜：第 2 幕 · 切尔诺伯格 · 分镜乙'), findsOneWidget);

        await tester.tap(find.text('整部作品'));
        await tester.pumpAndSettle();

        // 切换格式 MP4 -> WebM：默认 CRF 18 越出 WebM 区间，调整为 28 并提示。
        await tester.tap(find.text('WebM'));
        await tester.pumpAndSettle();
        expect(find.textContaining('原 CRF 18 超出 WEBM 常用区间'), findsOneWidget);

        // 独立导出音量初值继承 PlaybackSettings，修改不影响全局偏好。
        expect(find.text('60%'), findsOneWidget);
        expect(find.text('40%'), findsOneWidget);
        expect(find.text('90%'), findsOneWidget);
        expect(store.playbackSettings.master, 0.6);

        // 一级节奏档位快速切换。
        expect(find.text('舒缓（60ms / 2.5s）'), findsOneWidget);
        expect(find.text('标准（40ms / 1.8s）'), findsOneWidget);
        expect(find.text('紧凑（25ms / 1.2s）'), findsOneWidget);
        await tester.tap(find.text('紧凑（25ms / 1.2s）'));
        await tester.pumpAndSettle();
        expect(find.text('25 ms'), findsOneWidget);
        expect(find.text('1.2 s'), findsOneWidget);

        // 分支 > 10 处时按幕分组折叠，展示台词摘要且不出现行号。
        expect(find.text('重置默认路线'), findsOneWidget);
        expect(find.text('选项停留时长'), findsOneWidget);
        expect(find.text('第 1 幕 · 黎明（6 处）'), findsOneWidget);
        expect(find.text('第 2 幕 · 切尔诺伯格（6 处）'), findsOneWidget);
        expect(find.text('第 1 幕 · 黎明 · 第一幕分支前对白0'), findsOneWidget);
        expect(find.textContaining('（第 '), findsNothing);
        // 第二幕默认折叠，滚动至可见后展开即可看到子行。
        expect(find.text('第 2 幕 · 切尔诺伯格 · 第二幕分支前对白0'), findsNothing);
        final scene2Header = find.text('第 2 幕 · 切尔诺伯格（6 处）');
        await tester.ensureVisible(scene2Header);
        await tester.pumpAndSettle();
        await tester.tap(scene2Header);
        await tester.pumpAndSettle();
        expect(find.text('第 2 幕 · 切尔诺伯格 · 第二幕分支前对白0'), findsOneWidget);

        // 点击「重置默认路线」可将已改动分支恢复为默认首选项。
        final altChoice = find.text('路线B0');
        await tester.ensureVisible(altChoice);
        await tester.pumpAndSettle();
        await tester.tap(altChoice);
        await tester.pumpAndSettle();
        final resetBtn = find.text('重置默认路线');
        await tester.ensureVisible(resetBtn);
        await tester.pumpAndSettle();
        await tester.tap(resetBtn);
        await tester.pumpAndSettle();

        // 验证未污染全局播放偏好。
        expect(store.playbackSettings.typingMs, 40);
        expect(store.playbackSettings.autoDelay, 1.8);
      },
    );

    testWidgets('FFmpeg 安装失败折叠原始 stderr 并展示中文排障建议与重试按钮', (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '安装失败测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      const rawErr = 'SocketException: HTTP 502 Bad Gateway from mirror';
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
              initialFfmpegInstallError: rawErr,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('网络连接失败'), findsOneWidget);
      expect(find.text('重试安装'), findsOneWidget);
      expect(find.text('查看原始错误详情'), findsOneWidget);
      // 原始 stderr 默认折叠不可见。
      expect(find.text(rawErr), findsNothing);
      await tester.tap(find.text('查看原始错误详情'));
      await tester.pumpAndSettle();
      expect(find.text(rawErr), findsOneWidget);
    });

    testWidgets('桌面完成态展示「使用系统播放器打开成片」按钮', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '完成态测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
              initialResult: const VideoExportResult(
                outputPath: 'C:/temp/output.mp4',
                durationSeconds: 12.0,
                totalFrames: 360,
                staticFramesReused: 120,
                fileBytes: 1024 * 1024 * 5,
                encoderUsed: 'libx264',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('使用系统播放器打开成片'), findsOneWidget);
      expect(find.text('打开所在文件夹'), findsOneWidget);
    });
  });

  group('L-06 构图预览、前置预检、多预设批量与后台化重试', () {
    test('resolveVideoExportCompositionHint 与 extractRepresentativePreviewTargets', () {
      expect(
        resolveVideoExportCompositionHint(VideoCanvasLayout.landscape16x9),
        isNull,
      );
      expect(
        resolveVideoExportCompositionHint(VideoCanvasLayout.portrait9x16),
        '采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词',
      );
      expect(
        resolveVideoExportCompositionHint(VideoCanvasLayout.portrait3x4),
        '采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词',
      );

      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '代表帧测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('background', {'image': 'bg_room'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '欢迎回来，博士。'}),
              EditCommand('decision', {'options': '继续;休息', 'values': '1;2'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );
      final compiled = project.compile();
      final targets = extractRepresentativePreviewTargets(
        compiled,
        start: 0,
        end: compiled.script.commands.length,
      );
      expect(targets.length, 2);
      expect(targets[0].kind, PreviewFrameKind.dialogueOrCharacter);
      expect(targets[0].commandIndex, 1);
      expect(targets[1].kind, PreviewFrameKind.decision);
      expect(targets[1].commandIndex, 2);
    });

    test('formatPresetBatchFileName 带预设短标签与时间戳且 groupPresetTargetsByLayout 正确分组', () {
      final stamp = DateTime(2026, 12, 19, 23, 5);
      final name1 = formatPresetBatchFileName(
        '我的剧情',
        VideoExportPresetSpec.of(VideoExportPreset.bilibili1080p),
        stamp,
      );
      final name2 = formatPresetBatchFileName(
        '我的剧情',
        VideoExportPresetSpec.of(VideoExportPreset.xiaohongshuPortrait9x16),
        stamp,
      );
      expect(name1, '我的剧情_bilibili-1080p_20261219-2305.mp4');
      expect(name2, '我的剧情_xhs-9x16_20261219-2305.mp4');
      // 扩展名跟随最终生效的封装格式，而不是预设默认值。
      expect(
        formatPresetBatchFileName(
          '我的剧情',
          VideoExportPresetSpec.of(VideoExportPreset.bilibili1080p),
          stamp,
          format: VideoExportFormat.webm,
        ),
        '我的剧情_bilibili-1080p_20261219-2305.webm',
      );

      final t1 = VideoExportPresetTarget(
        preset: VideoExportPreset.compact720pMp4,
        config: VideoExportConfig.fromPreset(VideoExportPreset.compact720pMp4),
        outputPath: 'a.mp4',
      );
      final t2 = VideoExportPresetTarget(
        preset: VideoExportPreset.webm720p,
        config: VideoExportConfig.fromPreset(VideoExportPreset.webm720p),
        outputPath: 'b.webm',
      );
      final t3 = VideoExportPresetTarget(
        preset: VideoExportPreset.xiaohongshuPortrait9x16,
        config: VideoExportConfig.fromPreset(
          VideoExportPreset.xiaohongshuPortrait9x16,
        ),
        outputPath: 'c.mp4',
      );
      final groups = groupPresetTargetsByLayout([t1, t2, t3]);
      // compact720pMp4 与 webm720p 均为 1280x720@30fps 16:9，应归入同组共享离屏渲染帧。
      expect(groups.length, 2);
      expect(groups[0].map((t) => t.preset), [
        VideoExportPreset.compact720pMp4,
        VideoExportPreset.webm720p,
      ]);
      expect(groups[1].map((t) => t.preset), [
        VideoExportPreset.xiaohongshuPortrait9x16,
      ]);

      final sharedCost = estimateVideoExportRenderSeconds(
        [t1.config, t2.config],
        300,
      );
      final separateCost =
          estimateVideoExportRenderSeconds([t1.config], 300) +
          estimateVideoExportRenderSeconds([t2.config], 300);
      expect(sharedCost, lessThan(separateCost));
      expect(estimateVideoExportBytes(t1.config, 60), greaterThan(0));
    });

    test('DesktopVideoExporter.preflight 检出 [Video] 跳过、缺失素材、分支摘要与截断判定', () async {
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final resources = EditorPreviewResources(store);
      final catalog = MediaCatalog(
        variables: const {'bgm_missing': 'sound_beta_2/music/missing'},
        characters: const {},
        backgroundPpu: const {},
      );
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '预检测试',
        scenes: const [
          EditorScene('第 1 幕', [
            StoryBeat('开场', [
              EditCommand('background', {'image': 'bg_missing_room'}),
              EditCommand('video', {'res': 'videos/pv_intro.mp4'}),
              EditCommand('playmusic', {'key': r'$bgm_missing'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '准备出发。'}),
              EditCommand('decision', {'options': '路线甲;路线乙', 'values': '1;2'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      final cfg = VideoExportConfig.fromPreset(
        VideoExportPreset.bilibili1080p,
        choiceSelections: const {4: '2'},
      ).copyWith(maxDurationSeconds: 1.0);

      final report = await DesktopVideoExporter.preflight(
        project: project,
        resources: resources,
        store: store,
        settings: const PlaybackSettings(),
        configs: [
          cfg,
          VideoExportConfig.fromPreset(
            VideoExportPreset.xiaohongshuPortrait9x16,
          ),
        ],
        sceneIndex: 0,
        beatIndex: 0,
        catalogOverride: catalog,
      );

      expect(report.totalFrames, 30);
      expect(report.durationSeconds, closeTo(1.0, 0.05));
      expect(report.truncatedByLimit, isTrue);
      expect(report.skippedVideos.length, 1);
      expect(report.skippedVideos.first.resourceKey, 'videos/pv_intro.mp4');
      expect(report.missingAssets.length, greaterThanOrEqualTo(2));
      expect(
        report.missingAssets.any((a) => a.resourceKey == 'bg_missing_room'),
        isTrue,
      );
      expect(
        report.missingAssets.any((a) => a.resourceKey == r'$bgm_missing'),
        isTrue,
      );
      expect(report.decisionSummary.length, 1);
      expect(report.decisionSummary.first, contains('路线乙'));
      expect(report.estimatedBytesByPreset.length, 2);
      expect(report.estimatedBytes, greaterThan(0));
      expect(report.estimatedRenderSeconds, greaterThan(0));
      expect(report.firstLocatableIssue, isNotNull);
    });

    test('preflight 检出当前镜继承的背景与左右立绘，且忽略未选中分支素材', () async {
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((_) async => http.Response.bytes(Uint8List(0), 200)),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '继承依赖测试',
        scenes: const [
          EditorScene('第 1 幕', [
            StoryBeat('前镜', [
              EditCommand('background', {'image': 'bg_inherited'}),
              EditCommand('character', {'name': 'char_left', 'name2': 'char_right'}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '前镜结束。'}),
            ]),
            StoryBeat('当前镜', [
              EditCommand('decision', {'options': '路线甲;路线乙', 'values': '1;2'}),
              EditCommand('predicate', {'references': '1'}),
              EditCommand('background', {'image': 'bg_unselected_branch'}),
              EditCommand('predicate', {'references': '2'}),
              EditCommand('character', {'name': 'char_selected', 'name2': ''}),
              EditCommand('dialogue', {'name': '阿米娅', 'text': '当前镜。'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      final report = await DesktopVideoExporter.preflight(
        project: project,
        resources: EditorPreviewResources(store),
        store: store,
        settings: const PlaybackSettings(),
        // 第 3 条指令是当前镜的 decision，显式走「路线乙」。
        configs: [
          VideoExportConfig.fromPreset(
            VideoExportPreset.bilibili1080p,
            scope: VideoExportScope.currentBeat,
            choiceSelections: const {3: '2'},
          ),
        ],
        sceneIndex: 0,
        beatIndex: 1,
        catalogOverride: MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {},
        ),
      );

      final missingKeys =
          report.missingAssets.map((a) => a.resourceKey).toSet();
      // 进入当前镜时仍然生效的背景与左右双立绘都要报出。
      expect(missingKeys, contains('bg_inherited'));
      expect(missingKeys, contains('char_left'));
      expect(missingKeys, contains('char_right'));
      expect(missingKeys, contains('char_selected'));
      // 未选中分支里的素材不得误报。
      expect(missingKeys, isNot(contains('bg_unselected_branch')));
      // 继承缺失项定位到设置它的原指令所在分镜，便于跳转修复。
      final inheritedBg =
          report.missingAssets.firstWhere((a) => a.resourceKey == 'bg_inherited');
      expect(inheritedBg.beatIndex, 0);
      expect(inheritedBg.commandIndex, 0);
    });

    test('preflight 在前镜清空背景与停止音乐后不误报已清除的继承资源', () async {
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((_) async => http.Response.bytes(Uint8List(0), 200)),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcde0',
        title: '清除继承测试',
        scenes: const [
          EditorScene('第 1 幕', [
            StoryBeat('前镜清除', [
              EditCommand('background', {'image': 'bg_old'}),
              EditCommand('background', {'image': ''}),
              EditCommand('playmusic', {'key': r'$bgm_old'}),
              EditCommand('stopmusic', {}),
            ]),
            StoryBeat('当前镜', [
              EditCommand('dialogue', {'name': '阿米娅', 'text': '纯对白。'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      final report = await DesktopVideoExporter.preflight(
        project: project,
        resources: EditorPreviewResources(store),
        store: store,
        settings: const PlaybackSettings(),
        configs: [
          VideoExportConfig.fromPreset(
            VideoExportPreset.bilibili1080p,
          ).copyWith(
            scope: VideoExportScope.currentBeat,
            maxDurationSeconds: 1.0,
          ),
        ],
        sceneIndex: 0,
        beatIndex: 1,
        catalogOverride: MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {},
        ),
      );

      expect(report.missingAssets, isEmpty);
    });

    test('preflight 依据引擎实际执行轨迹跳过 warp 绕过的不可达背景', () async {
      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient((_) async => http.Response.bytes(Uint8List(0), 200)),
      );
      addTearDown(store.close);
      final resources = EditorPreviewResources(store);
      addTearDown(resources.dispose);
      final project = EditorProject.create('跳转预检').copyWith(
        scenes: const [
          EditorScene('幕', [
            StoryBeat('镜', [
              EditCommand('warp', {'name': 'end'}),
              EditCommand('background', {'image': 'local_unreachable'}),
              EditCommand('label', {'name': 'end'}),
              EditCommand('dialogue', {'name': '甲', 'text': '到达'}),
            ]),
          ]),
        ],
      );

      final report = await DesktopVideoExporter.preflight(
        project: project,
        resources: resources,
        store: store,
        settings: const PlaybackSettings(),
        configs: [
          VideoExportConfig.fromPreset(VideoExportPreset.bilibili1080p),
        ],
        sceneIndex: 0,
        beatIndex: 0,
        catalogOverride: MediaCatalog(
          variables: const {},
          characters: const {},
          backgroundPpu: const {},
        ),
      );

      expect(report.missingAssets, isEmpty);
    });

    test('VideoExportBackgroundController 管理最小化、恢复、完成与取消状态', () {
      VideoExportBackgroundController? completed;
      final ctrl = VideoExportBackgroundController(
        projectTitle: '测试',
        selectedPresets: const [VideoExportPreset.bilibili1080p],
        baseConfig: const VideoExportConfig(),
        outputTarget: 'C:/out.mp4',
        isBatch: false,
        onCompleted: (c) => completed = c,
      );
      expect(ctrl.exporting, isTrue);
      expect(ctrl.minimized, isFalse);

      ctrl.minimize();
      expect(ctrl.minimized, isTrue);
      ctrl.restore();
      expect(ctrl.minimized, isFalse);

      ctrl.completeSingle(
        const VideoExportResult(
          outputPath: 'C:/out.mp4',
          durationSeconds: 10,
          totalFrames: 300,
          staticFramesReused: 100,
          fileBytes: 1024,
          encoderUsed: 'libx264',
        ),
      );
      expect(completed, same(ctrl));
      expect(ctrl.succeeded, isTrue);
      expect(ctrl.hasFinished, isTrue);
    });

    testWidgets('构图预览切换 9:16 / 3:4 展示氛围延伸说明且支持代表帧切换与多预设勾选', (tester) async {
      tester.view.physicalSize = const Size(1280, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '预览与多预设测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜1', [
              EditCommand('dialogue', {'name': '阿米娅', 'text': '你好，博士。'}),
              EditCommand('decision', {'options': '选项A;选项B', 'values': '1;2'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('video-export-composition-preview')),
        findsOneWidget,
      );
      expect(find.text('16:9 横屏构图'), findsOneWidget);
      expect(find.text('代表帧 · 对白'), findsOneWidget);
      expect(find.text('代表帧 · 分支'), findsOneWidget);
      expect(
        find.text('采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词'),
        findsNothing,
      );

      // 切换代表帧。
      await tester.tap(find.text('代表帧 · 分支'));
      await tester.pumpAndSettle();

      // 勾选竖屏 9:16 预设（触发多选 + 切换主预览为 9:16）。
      await tester.tap(
        find.byKey(const ValueKey('preset-check-xiaohongshuPortrait9x16')),
      );
      await tester.pumpAndSettle();
      expect(find.text('9:16 竖屏构图'), findsOneWidget);
      expect(
        find.text('采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词'),
        findsOneWidget,
      );
      expect(find.text('预检并批量导出（2 个预设）'), findsOneWidget);

      // 切换为 3:4 卡片预设同样显示说明。
      await tester.tap(find.text('小红书 3:4 视频'));
      await tester.pumpAndSettle();
      expect(find.text('3:4 卡片构图'), findsOneWidget);
      expect(
        find.text('采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词'),
        findsOneWidget,
      );
    });

    testWidgets('预检确认面板展示跳过/缺失清单并支持「去定位修复」回调', (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '预检面板测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      (int, int, int)? located;
      const report = VideoExportPreflightReport(
        durationSeconds: 1800,
        totalFrames: 54000,
        estimatedBytes: 120 * 1024 * 1024,
        estimatedBytesByPreset: {
          VideoExportPreset.bilibili1080p: 120 * 1024 * 1024,
        },
        estimatedRenderSeconds: 180,
        truncatedByLimit: true,
        maxDurationSeconds: 1800,
        skippedVideos: [
          VideoExportPreflightVideoSkip(
            sceneIndex: 0,
            beatIndex: 0,
            commandIndex: 2,
            line: 5,
            locationLabel: '第一幕 / 分镜 / 指令 3',
            resourceKey: 'pv.mp4',
          ),
        ],
        missingAssets: [
          VideoExportPreflightMissingAsset(
            kind: '背景图',
            resourceKey: 'bg_missing',
            reason: '未缓存',
            sceneIndex: 0,
            beatIndex: 0,
            commandIndex: 1,
            locationLabel: '第一幕 / 分镜 / 指令 2',
          ),
        ],
        decisionSummary: ['第一幕 · 一 → 选择「路线A」'],
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
              initialPreflightReport: report,
              onLocateIssue: (si, bi, ci) => located = (si, bi, ci),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('导出预检确认'), findsOneWidget);
      expect(find.textContaining('触发时长截断上限'), findsOneWidget);
      expect(find.textContaining('pv.mp4'), findsOneWidget);
      expect(find.textContaining('bg_missing'), findsOneWidget);
      expect(find.text('忽略并继续导出'), findsOneWidget);
      expect(find.text('去定位修复'), findsOneWidget);

      await tester.tap(find.text('去定位修复'));
      await tester.pumpAndSettle();
      expect(located, (0, 0, 1));
    });

    testWidgets('失败后保留路径支持原地重试且进行中可最小化到后台', (tester) async {
      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: '后台与重试测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      var pickCalled = 0;
      String? retriedPath;
      var minimizedCalled = false;
      VideoExportBackgroundController? capturedController;
      final completer = Completer<VideoExportResult>();

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
              initialError: '编码器意外退出',
              initialOutputPath: 'C:/exports/saved.mp4',
              pickOutputPathOverride: (_, _) async {
                pickCalled++;
                return 'C:/exports/new.mp4';
              },
              onBackgroundStarted: (c) => capturedController = c,
              onMinimizeToBackground: () => minimizedCalled = true,
              exportRunner: (_, path, _, onProgress) {
                retriedPath = path;
                onProgress(
                  const VideoExportProgress(
                    phase: VideoExportPhase.renderingFrames,
                    stepIndex: 4,
                    totalSteps: 4,
                    label: '正在渲染视频帧…',
                    fraction: 0.45,
                  ),
                );
                return completer.future;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('原地重试'), findsWidgets);
      await tester.tap(find.text('原地重试').last);
      await tester.pump();
      await tester.pump();

      expect(pickCalled, 0);
      expect(retriedPath, 'C:/exports/saved.mp4');
      expect(find.text('最小化到后台'), findsOneWidget);

      await tester.tap(find.text('最小化到后台'));
      await tester.pump();
      expect(minimizedCalled, isTrue);
      expect(capturedController?.minimized, isTrue);
      expect(capturedController?.cancelToken.isCancelled, isFalse);

      completer.complete(
        const VideoExportResult(
          outputPath: 'C:/exports/saved.mp4',
          durationSeconds: 5,
          totalFrames: 150,
          staticFramesReused: 50,
          fileBytes: 2048,
          encoderUsed: 'libx264',
        ),
      );
      await tester.pumpAndSettle();
      expect(capturedController?.succeeded, isTrue);
    });

    testWidgets('Android 端展示前台约束提醒且禁用多预设勾选', (tester) async {
      tester.view.physicalSize = const Size(900, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final store = AssetStore(
        cache: MemoryCache(),
        client: MockClient(
          (_) async => http.Response.bytes(Uint8List(0), 200),
        ),
      );
      addTearDown(store.close);
      final project = EditorProject(
        id: '0123456789abcdef0123456789abcdef',
        title: 'Android 测试',
        scenes: const [
          EditorScene('第一幕', [
            StoryBeat('分镜', [
              EditCommand('dialogue', {'name': '甲', 'text': '一'}),
            ]),
          ]),
        ],
        updatedAt: DateTime.utc(2026, 1, 1),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoExportDialog(
              project: project,
              resources: EditorPreviewResources(store),
              store: store,
              settings: const PlaybackSettings(),
              sceneIndex: 0,
              beatIndex: 0,
              autoDetectFfmpeg: false,
              isAndroidOverride: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('前台导出约束'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('preset-check-bilibili1080p')),
        findsNothing,
      );
    });
  });
}

class _EmptyAudioAssetStore extends AssetStore {
  _EmptyAudioAssetStore({required super.cache, required super.client});

  @override
  Future<Uint8List> loadTransient(
    Uri uri, {
    String? story,
    List<Uri> alternates = const [],
    CacheControl? control,
    Duration? timeout,
    bool skipCache = false,
  }) async => Uint8List(0);
}

import 'dart:math' as math;
import 'dart:typed_data';

import 'audio_timeline_recorder.dart';

/// 音频轨上的单段线性音量包络（从 [startSample] 到 [endSample]，由 [fromGain] 过渡到 [toGain]）。
class _GainSegment {
  const _GainSegment({
    required this.startSample,
    required this.endSample,
    required this.fromGain,
    required this.toGain,
  });

  final int startSample;
  final int endSample;
  final double fromGain;
  final double toGain;
}

class _ScheduledTrack {
  _ScheduledTrack({
    required this.channel,
    required this.isMusic,
    required this.startSample,
    required this.introUri,
    required this.keyUri,
    required this.loop,
    required this.initialGain,
  });

  final String channel;
  final bool isMusic;
  final int startSample;
  final Uri? introUri;
  final Uri keyUri;
  final bool loop;
  final double initialGain;

  final List<_GainSegment> segments = [];
  int? stopSample;

  /// 计算 [sample] 时刻尚未被打断时的有效增益（0–1），用于叠加新包络时的起点采样。
  double gainAt(int sample) {
    var current = initialGain;
    for (final seg in segments) {
      if (sample < seg.startSample) break;
      if (seg.endSample <= seg.startSample || sample >= seg.endSample) {
        current = seg.toGain;
      } else {
        final t =
            (sample - seg.startSample) / (seg.endSample - seg.startSample);
        current = seg.fromGain + (seg.toGain - seg.fromGain) * t;
      }
    }
    return current;
  }

  /// 在 [atSample] 起施加一段线性音量变化；会截断晚于 [atSample] 的旧渐变，
  /// 行为对齐 [JustAudioOutput] 中递增 fade token 取消未完成渐变的逻辑。
  void applyFade({
    required int atSample,
    required int durationSamples,
    required double targetGain,
    bool stopAtEnd = false,
  }) {
    final from = gainAt(atSample);
    segments.removeWhere((seg) => seg.startSample >= atSample);
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.endSample > atSample) {
        segments[i] = _GainSegment(
          startSample: seg.startSample,
          endSample: atSample,
          fromGain: seg.fromGain,
          toGain: from,
        );
      }
    }
    final end = atSample + math.max<int>(0, durationSamples);
    segments.add(
      _GainSegment(
        startSample: atSample,
        endSample: end,
        fromGain: from,
        toGain: targetGain.clamp(0.0, 1.0),
      ),
    );
    if (stopAtEnd) {
      stopSample = stopSample == null ? end : math.min<int>(stopSample!, end);
    }
  }
}

/// 纯 Dart 离线多轨浮点混音器。
///
/// 消费 [AudioTimelineRecorder] 记录的精确时间轴事件与已统一解码为
/// 48kHz 立体声交错 `Float32List` 的音源，精确还原：
/// - BGM `intro → key` 采样级无缝循环衔接；
/// - `crossfade` 交叉淡化与 `musicvolume`/`soundvolume` 多段线性包络；
/// - 多通道音效顶替、延迟取消与循环环境音；
/// - 尾部平滑淡出与软限幅（防止多音轨叠加削波），最终编码为 16-bit PCM WAV。
class OfflineAudioMixer {
  static const int defaultSampleRate = 48000;
  static const int channels = 2;

  /// 将离线时间轴与去重音源混音为 16-bit 立体声 PCM WAV 字节。
  static Uint8List mixToWav({
    required List<RecordedAudioEvent> events,
    required Map<Uri, Float32List> decodedStereoPcm,
    required double totalDurationSeconds,
    int sampleRate = defaultSampleRate,
    double masterVolume = 0.8,
    double bgmVolume = 0.75,
    double sfxVolume = 0.85,
    double tailFadeOutSeconds = 0.6,
  }) {
    final pcm16 = mixToInt16Pcm(
      events: events,
      decodedStereoPcm: decodedStereoPcm,
      totalDurationSeconds: totalDurationSeconds,
      sampleRate: sampleRate,
      masterVolume: masterVolume,
      bgmVolume: bgmVolume,
      sfxVolume: sfxVolume,
      tailFadeOutSeconds: tailFadeOutSeconds,
    );
    return encodeWav16(pcm16, sampleRate: sampleRate, channels: channels);
  }

  /// 将离线时间轴与音源混音为交错立体声 16-bit 有符号整型 PCM（长度 = 总帧数 × 2）。
  static Int16List mixToInt16Pcm({
    required List<RecordedAudioEvent> events,
    required Map<Uri, Float32List> decodedStereoPcm,
    required double totalDurationSeconds,
    int sampleRate = defaultSampleRate,
    double masterVolume = 0.8,
    double bgmVolume = 0.75,
    double sfxVolume = 0.85,
    double tailFadeOutSeconds = 0.6,
  }) {
    final totalFrames = math.max(1, (totalDurationSeconds * sampleRate).ceil());
    final tracks = _scheduleTracks(
      events: events,
      sampleRate: sampleRate,
      masterVolume: masterVolume.clamp(0.0, 1.0),
      bgmVolume: bgmVolume.clamp(0.0, 1.0),
      sfxVolume: sfxVolume.clamp(0.0, 1.0),
    );

    final mixBuffer = Float32List(totalFrames * channels);
    for (final track in tracks) {
      final keyPcm = decodedStereoPcm[track.keyUri];
      if (keyPcm == null || keyPcm.length < channels) continue;
      final introPcm = track.introUri == null
          ? null
          : decodedStereoPcm[track.introUri!];
      final introFrames = introPcm == null ? 0 : introPcm.length ~/ channels;
      final keyFrames = keyPcm.length ~/ channels;

      final start = math.max(0, track.startSample);
      if (start >= totalFrames) continue;

      var end = totalFrames;
      if (track.stopSample != null) {
        end = math.min(end, track.stopSample!);
      }
      if (!track.loop) {
        end = math.min(end, track.startSample + introFrames + keyFrames);
      }
      if (end <= start) continue;

      // 用顺序游标评估包络，将每个采样点的增益计算控制在 O(1)。
      final segments = track.segments;
      var segIndex = 0;
      var heldGain = track.initialGain;
      while (segIndex < segments.length &&
          segments[segIndex].endSample <= start) {
        heldGain = segments[segIndex].toGain;
        segIndex++;
      }

      for (var frame = start; frame < end; frame++) {
        while (segIndex < segments.length &&
            segments[segIndex].endSample <= frame) {
          heldGain = segments[segIndex].toGain;
          segIndex++;
        }
        double gain = heldGain;
        if (segIndex < segments.length) {
          final seg = segments[segIndex];
          if (frame >= seg.startSample) {
            if (seg.endSample <= seg.startSample) {
              gain = seg.toGain;
            } else {
              final t =
                  (frame - seg.startSample) / (seg.endSample - seg.startSample);
              gain = seg.fromGain + (seg.toGain - seg.fromGain) * t;
            }
          }
        }
        if (gain <= 1e-6) continue;

        final rel = frame - track.startSample;
        double left;
        double right;
        if (introPcm != null && rel < introFrames) {
          final idx = rel * channels;
          left = introPcm[idx];
          right = introPcm[idx + 1];
        } else {
          final loopRel = rel - introFrames;
          final srcFrame = track.loop ? (loopRel % keyFrames) : loopRel;
          if (srcFrame < 0 || srcFrame >= keyFrames) continue;
          final idx = srcFrame * channels;
          left = keyPcm[idx];
          right = keyPcm[idx + 1];
        }
        final outIdx = frame * channels;
        mixBuffer[outIdx] += (left * gain);
        mixBuffer[outIdx + 1] += (right * gain);
      }
    }

    // 尾部平滑淡出，防止成片结尾音频骤断产生爆音。
    final tailFadeFrames = math.min(
      totalFrames,
      math.max(0, (tailFadeOutSeconds * sampleRate).round()),
    );
    if (tailFadeFrames > 0) {
      final fadeStart = totalFrames - tailFadeFrames;
      for (var frame = fadeStart; frame < totalFrames; frame++) {
        final factor = 1.0 - (frame - fadeStart) / tailFadeFrames;
        final idx = frame * channels;
        mixBuffer[idx] *= factor;
        mixBuffer[idx + 1] *= factor;
      }
    }

    // 软限幅并量化为 16-bit 有符号整型 PCM。
    final out = Int16List(totalFrames * channels);
    for (var i = 0; i < mixBuffer.length; i++) {
      final limited = _softLimit(mixBuffer[i]);
      out[i] = (limited * 32767.0).round().clamp(-32768, 32767);
    }
    return out;
  }

  /// 按时间顺序调度所有音轨事件，复刻 [JustAudioOutput] 的通道覆盖、延迟取消与渐变语义。
  static List<_ScheduledTrack> _scheduleTracks({
    required List<RecordedAudioEvent> events,
    required int sampleRate,
    required double masterVolume,
    required double bgmVolume,
    required double sfxVolume,
  }) {
    final sorted = events.indexed.toList()
      ..sort((a, b) {
        final cmp = a.$2.timeSeconds.compareTo(b.$2.timeSeconds);
        return cmp != 0 ? cmp : a.$1.compareTo(b.$1);
      });

    // 阶段 1：模拟请求令牌以剔除延迟期间被同通道新指令取消的 play 事件。
    final channelEpoch = <String, int>{};
    final effectiveActions = <({int sample, int order, _ResolvedOp op})>[];

    for (var i = 0; i < sorted.length; i++) {
      final event = sorted[i].$2;
      final cmdSample = math.max(0, (event.timeSeconds * sampleRate).round());
      switch (event.action) {
        case RecordedAudioAction.play:
          if (event.keyUri == null) break;
          final token = (channelEpoch[event.channel] ?? 0) + 1;
          channelEpoch[event.channel] = token;
          final startSample =
              cmdSample +
              math.max<int>(0, (event.delaySeconds * sampleRate).round());
          effectiveActions.add((
            sample: startSample,
            order: i,
            op: _ResolvedPlay(event: event, token: token),
          ));
        case RecordedAudioAction.stop:
          if (event.channel.isEmpty && !event.isMusic) {
            for (final ch in channelEpoch.keys.toList()) {
              if (ch != 'music') {
                channelEpoch[ch] = (channelEpoch[ch] ?? 0) + 1;
              }
            }
          } else {
            channelEpoch[event.channel] =
                (channelEpoch[event.channel] ?? 0) + 1;
          }
          effectiveActions.add((
            sample: cmdSample,
            order: i,
            op: _ResolvedStop(
              event: event,
              snapshotEpochs: Map<String, int>.from(channelEpoch),
            ),
          ));
        case RecordedAudioAction.volume:
          effectiveActions.add((
            sample: cmdSample,
            order: i,
            op: _ResolvedVolume(event: event),
          ));
      }
    }

    // 阶段 2：按实际生效时刻（含 play.delay）排序并写入各音轨包络。
    // 需检查延迟起播的 play 是否已被在它实际起播前发出的同通道指令覆盖。
    final cancelledTokens = <(String, int)>{};
    for (var i = 0; i < effectiveActions.length; i++) {
      final current = effectiveActions[i];
      if (current.op is! _ResolvedPlay) continue;
      final play = current.op as _ResolvedPlay;
      final cmdSample = math.max(
        0,
        (play.event.timeSeconds * sampleRate).round(),
      );
      if (current.sample <= cmdSample) continue;
      for (var j = 0; j < sorted.length; j++) {
        final later = sorted[j].$2;
        if (j <= current.order) continue;
        final laterSample = math.max(
          0,
          (later.timeSeconds * sampleRate).round(),
        );
        if (laterSample > current.sample) break;
        final cancelsSameChannel =
            (later.action == RecordedAudioAction.play &&
                later.channel == play.event.channel) ||
            (later.action == RecordedAudioAction.stop &&
                (later.channel == play.event.channel ||
                    (later.channel.isEmpty &&
                        !later.isMusic &&
                        !play.event.isMusic)));
        if (cancelsSameChannel) {
          cancelledTokens.add((play.event.channel, play.token));
          break;
        }
      }
    }

    effectiveActions.sort((a, b) {
      final cmp = a.sample.compareTo(b.sample);
      return cmp != 0 ? cmp : a.order.compareTo(b.order);
    });

    double scaleGain(double raw, bool isMusic) =>
        raw.clamp(0.0, 1.0) * masterVolume * (isMusic ? bgmVolume : sfxVolume);

    final allTracks = <_ScheduledTrack>[];
    final activeChannels = <String, _ScheduledTrack>{};

    for (final entry in effectiveActions) {
      final sample = entry.sample;
      final op = entry.op;
      if (op is _ResolvedPlay) {
        if (cancelledTokens.contains((op.event.channel, op.token))) continue;
        final event = op.event;
        final fadeSamples = math.max(
          0,
          (event.fadeSeconds * sampleRate).round(),
        );
        final previous = activeChannels[event.channel];
        if (previous != null) {
          previous.applyFade(
            atSample: sample,
            durationSamples: fadeSamples,
            targetGain: 0,
            stopAtEnd: true,
          );
        }
        final target = scaleGain(event.volume, event.isMusic);
        final track = _ScheduledTrack(
          channel: event.channel,
          isMusic: event.isMusic,
          startSample: sample,
          introUri: event.introUri,
          keyUri: event.keyUri!,
          loop: event.loop,
          initialGain: fadeSamples > 0 ? 0.0 : target,
        );
        if (fadeSamples > 0) {
          track.applyFade(
            atSample: sample,
            durationSamples: fadeSamples,
            targetGain: target,
          );
        }
        activeChannels[event.channel] = track;
        allTracks.add(track);
      } else if (op is _ResolvedStop) {
        final event = op.event;
        final fadeSamples = math.max(
          0,
          (event.fadeSeconds * sampleRate).round(),
        );
        final names = event.channel.isEmpty && !event.isMusic
            ? activeChannels.keys.where((ch) => ch != 'music').toList()
            : [event.channel];
        for (final name in names) {
          final track = activeChannels.remove(name);
          track?.applyFade(
            atSample: sample,
            durationSamples: fadeSamples,
            targetGain: 0,
            stopAtEnd: true,
          );
        }
      } else if (op is _ResolvedVolume) {
        final event = op.event;
        final track = activeChannels[event.channel];
        if (track != null) {
          final fadeSamples = math.max(
            0,
            (event.fadeSeconds * sampleRate).round(),
          );
          track.applyFade(
            atSample: sample,
            durationSamples: fadeSamples,
            targetGain: scaleGain(event.volume, event.isMusic),
          );
        }
      }
    }

    return allTracks;
  }

  /// 平滑软限幅：0.92 以下线性透传，超出后用双曲正切渐近压向 ±1.0，避免多轨叠加削波失真。
  static double _softLimit(double sample) {
    const threshold = 0.92;
    final absVal = sample.abs();
    if (absVal <= threshold) return sample;
    const headroom = 1.0 - threshold;
    final excess = (absVal - threshold) / headroom;
    // tanh(x) = (e^(2x) - 1) / (e^(2x) + 1)
    final e2x = math.exp(2.0 * excess.clamp(0.0, 20.0));
    final tanhVal = (e2x - 1.0) / (e2x + 1.0);
    final compressed = threshold + headroom * tanhVal;
    return sample.isNegative ? -compressed : compressed;
  }

  /// 将 16-bit 交错 PCM 封装为标准 RIFF/WAVE 字节。
  static Uint8List encodeWav16(
    Int16List pcm, {
    int sampleRate = defaultSampleRate,
    int channels = channels,
  }) {
    const bitsPerSample = 16;
    final dataBytes = pcm.length * 2;
    final byteRate = sampleRate * channels * (bitsPerSample ~/ 8);
    final blockAlign = channels * (bitsPerSample ~/ 8);
    final wav = Uint8List(44 + dataBytes);
    final header = ByteData.sublistView(wav, 0, 44);

    void writeAscii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        wav[offset + i] = text.codeUnitAt(i);
      }
    }

    writeAscii(0, 'RIFF');
    header.setUint32(4, 36 + dataBytes, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    header.setUint32(16, 16, Endian.little); // PCM fmt chunk 长度
    header.setUint16(20, 1, Endian.little); // PCM 线性格式
    header.setUint16(22, channels, Endian.little);
    header.setUint32(24, sampleRate, Endian.little);
    header.setUint32(28, byteRate, Endian.little);
    header.setUint16(32, blockAlign, Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);
    writeAscii(36, 'data');
    header.setUint32(40, dataBytes, Endian.little);

    // 显式按小端写入 16-bit 采样，不依赖宿主字节序。
    final body = ByteData.sublistView(wav, 44);
    for (var i = 0; i < pcm.length; i++) {
      body.setInt16(i * 2, pcm[i], Endian.little);
    }
    return wav;
  }
}

sealed class _ResolvedOp {
  const _ResolvedOp();
}

class _ResolvedPlay extends _ResolvedOp {
  const _ResolvedPlay({required this.event, required this.token});
  final RecordedAudioEvent event;
  final int token;
}

class _ResolvedStop extends _ResolvedOp {
  const _ResolvedStop({required this.event, required this.snapshotEpochs});
  final RecordedAudioEvent event;
  final Map<String, int> snapshotEpochs;
}

class _ResolvedVolume extends _ResolvedOp {
  const _ResolvedVolume({required this.event});
  final RecordedAudioEvent event;
}

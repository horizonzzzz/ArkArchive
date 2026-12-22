import 'dart:math' as math;
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/preview_runner/audio_feature_extractor.dart';
import 'package:flutter_test/flutter_test.dart';

/// 合成一段带首尾静音与两处脉冲的 16 kHz 单声道信号，用于验证特征检测。
Float32List _syntheticSamples({int sampleRate = 16000}) {
  const totalSeconds = 1.6;
  final length = (sampleRate * totalSeconds).round();
  final samples = Float32List(length);
  void tone(double from, double to, double frequency, double amplitude) {
    final start = (from * sampleRate).round();
    final end = (to * sampleRate).round();
    for (var i = start; i < end && i < length; i++) {
      samples[i] =
          amplitude * math.sin(2 * math.pi * frequency * i / sampleRate);
    }
  }

  tone(0.3, 0.5, 440, 0.5);
  tone(0.9, 1.0, 880, 0.95);
  return samples;
}

Uint8List _wavBytes(PcmAudio pcm) {
  final floats = pcm.channels == 1 ? pcm.samples : pcm.toMono();
  return encodePcm16Wav(floats, sampleRate: pcm.sampleRate);
}

Uint8List _float32Wav(Float32List samples, {int sampleRate = 16000}) {
  const channels = 1;
  final pcmBytes = samples.length * 4;
  final out = Uint8List(44 + pcmBytes);
  final data = ByteData.sublistView(out);
  void ascii(int at, String value) {
    for (var i = 0; i < value.length; i++) {
      out[at + i] = value.codeUnitAt(i);
    }
  }

  ascii(0, 'RIFF');
  data.setUint32(4, 36 + pcmBytes, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  data.setUint32(16, 16, Endian.little);
  data.setUint16(20, 3, Endian.little); // IEEE float
  data.setUint16(22, channels, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channels * 4, Endian.little);
  data.setUint16(32, channels * 4, Endian.little);
  data.setUint16(34, 32, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, pcmBytes, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    data.setFloat32(44 + i * 4, samples[i], Endian.little);
  }
  return out;
}

void main() {
  const extractor = AudioFeatureExtractor();
  final pcm = PcmAudio(samples: _syntheticSamples(), sampleRate: 16000);
  final wav = _wavBytes(pcm);

  group('AudioFeatureExtractor WAV 分析', () {
    test('准确检测总时长、首尾静音与显著静音区间', () async {
      final features = await extractor.analyzeWavBytes(
        wav,
        introDurationMs: 300,
      );

      expect(features.available, isTrue, reason: features.unavailableReason);
      expect(features.totalDurationMs, closeTo(1600, 1));
      expect(features.introDurationMs, 300);
      expect(features.leadingSilenceMs, closeTo(300, 25));
      expect(features.trailingSilenceMs, closeTo(600, 25));

      final intervals = features.silenceIntervals;
      expect(intervals.length, greaterThanOrEqualTo(3));
      expect(intervals.first.startMs, closeTo(0, 1));
      expect(intervals.first.endMs, closeTo(300, 25));
      expect(
        intervals.any(
          (range) =>
              range.startMs >= 480 &&
              range.startMs <= 520 &&
              range.endMs >= 880 &&
              range.endMs <= 920,
        ),
        isTrue,
        reason: '中间静音 0.5s~0.9s 应被检出：$intervals',
      );
      expect(intervals.last.endMs, closeTo(1600, 1));
    });

    test('能量峰值集中在两段脉冲附近且有数量上限', () async {
      final features = await extractor.analyzeWavBytes(wav);

      final peaks = features.energyPeakTimestampsMs;
      expect(peaks, isNotEmpty);
      expect(peaks.length, lessThanOrEqualTo(extractor.maxEnergyPeaks));
      expect(
        peaks.any((ms) => ms >= 280 && ms <= 500),
        isTrue,
        reason: '第一段脉冲应有峰值：$peaks',
      );
      expect(
        peaks.any((ms) => ms >= 890 && ms <= 1000),
        isTrue,
        reason: '第二段脉冲应有峰值：$peaks',
      );
    });

    test('响度包络按桶给出峰值与平均 RMS', () async {
      final features = await extractor.analyzeWavBytes(wav);

      final buckets = features.loudnessEnvelopeSummary;
      expect(buckets.length, extractor.loudnessBucketCount);
      expect(buckets.first.startMs, 0);
      expect(buckets.last.endMs, closeTo(1600, 1));
      final quiet = buckets.first;
      expect(quiet.peakDbfs, lessThan(-50));
      final loud = buckets.firstWhere(
        (bucket) => bucket.startMs <= 950 && bucket.endMs > 950,
      );
      expect(loud.peakDbfs, greaterThan(-10));
      expect(features.peakDbfs, greaterThan(-10));
      expect(features.toJson()['available'], isTrue);
    });

    test('32 位浮点 WAV 同样可解析', () async {
      final features = await extractor.analyzeWavBytes(
        _float32Wav(_syntheticSamples()),
      );

      expect(features.available, isTrue, reason: features.unavailableReason);
      expect(features.totalDurationMs, closeTo(1600, 1));
    });

    test('多声道 PCM 下混后保持时长', () {
      final mono = _syntheticSamples();
      final stereo = Float32List(mono.length * 2);
      for (var i = 0; i < mono.length; i++) {
        stereo[i * 2] = mono[i];
        stereo[i * 2 + 1] = 0;
      }
      final features = extractor.analyzePcm(
        PcmAudio(samples: stereo, sampleRate: 16000, channels: 2),
      );
      expect(features.available, isTrue);
      expect(features.totalDurationMs, closeTo(1600, 1));
      expect(features.silenceIntervals, isNotEmpty);
    });
  });

  group('AudioFeatureExtractor 降级与外部解码', () {
    test('无解码器时压缩格式优雅降级且不抛异常', () async {
      final bytes = Uint8List.fromList([
        0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, // ID3
        ...List<int>.filled(64, 0x55),
      ]);
      final features = await extractor.analyzeBytes(bytes, formatHint: 'mp3');

      expect(features.available, isFalse);
      expect(features.unavailableReason, contains('解码器'));
      expect(features.silenceIntervals, isEmpty);
      expect(features.energyPeakTimestampsMs, isEmpty);
      expect(features.toJson()['available'], isFalse);
    });

    test('外部解码器成功时返回可分析特征', () async {
      final custom = AudioFeatureExtractor(
        externalDecoder: (bytes, hint) async => pcm,
      );
      final features = await custom.analyzeBytes(
        Uint8List.fromList([1, 2, 3, 4]),
        formatHint: 'ogg',
      );

      expect(features.available, isTrue);
      expect(features.totalDurationMs, closeTo(1600, 1));
    });

    test('外部解码器返回 null 或抛错时降级', () async {
      final nullDecoder = AudioFeatureExtractor(
        externalDecoder: (bytes, hint) async => null,
      );
      final nullResult = await nullDecoder.analyzeBytes(Uint8List(4));
      expect(nullResult.available, isFalse);

      final throwing = AudioFeatureExtractor(
        externalDecoder: (bytes, hint) async => throw StateError('boom'),
      );
      final failed = await throwing.analyzeBytes(Uint8List(4));
      expect(failed.available, isFalse);
      expect(failed.unavailableReason, contains('boom'));
    });

    test('损坏的 WAV 头与空 PCM 均返回不可用原因', () async {
      final broken = await extractor.analyzeWavBytes(
        Uint8List.fromList(List<int>.filled(12, 0)),
      );
      expect(broken.available, isFalse);
      expect(broken.unavailableReason, isNotNull);

      final empty = extractor.analyzePcm(
        PcmAudio(samples: Float32List(0), sampleRate: 16000),
      );
      expect(empty.available, isFalse);
    });

    test('describeWavBytes 输出 JSON 友好摘要', () async {
      final json = await describeWavBytes(wav, introDurationMs: 300);
      expect(json['available'], isTrue);
      expect(json['introDurationMs'], 300);
      expect((json['energyPeakTimestampsMs'] as List), isNotEmpty);
    });

    test('isWav 只认 RIFF/WAVE 容器', () {
      expect(AudioFeatureExtractor.isWav(wav), isTrue);
      expect(
        AudioFeatureExtractor.isWav(
          Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12]),
        ),
        isFalse,
      );
    });
  });
}

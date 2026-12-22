import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// 一段连续时间区间（毫秒，左闭右开）。
class AudioTimeRange {
  const AudioTimeRange(this.startMs, this.endMs);

  final double startMs, endMs;

  double get durationMs => math.max(0, endMs - startMs);

  Map<String, Object> toJson() => {
    'startMs': _round(startMs),
    'endMs': _round(endMs),
  };
}

/// 响度包络摘要中的单个时间桶。
class AudioLoudnessBucket {
  const AudioLoudnessBucket({
    required this.startMs,
    required this.endMs,
    required this.peakDbfs,
    required this.averageRmsDbfs,
  });

  final double startMs, endMs, peakDbfs, averageRmsDbfs;

  Map<String, Object> toJson() => {
    'startMs': _round(startMs),
    'endMs': _round(endMs),
    'peakDbfs': _round(peakDbfs),
    'averageRmsDbfs': _round(averageRmsDbfs),
  };
}

/// 结构化声学特征：供 `asset_preview` 与 `story_preview` 共用。
///
/// 全部数值来自本地解码后的 PCM 采样，不依赖播放设备；解码器缺失时返回
/// `available: false` 并给出可展示的原因，而不是抛错。
class AudioAcousticFeatures {
  const AudioAcousticFeatures({
    required this.available,
    this.unavailableReason,
    this.totalDurationMs = 0,
    this.introDurationMs = 0,
    this.silenceIntervals = const [],
    this.energyPeakTimestampsMs = const [],
    this.loudnessEnvelopeSummary = const [],
    this.leadingSilenceMs = 0,
    this.trailingSilenceMs = 0,
    this.peakDbfs = 0,
  });

  const AudioAcousticFeatures.unavailable(String reason)
    : this(available: false, unavailableReason: reason);

  final bool available;
  final String? unavailableReason;
  final double totalDurationMs;

  /// 首段有效声音之前的时长；显式传入的 intro 时长优先于静音推导值。
  final double introDurationMs;
  final List<AudioTimeRange> silenceIntervals;
  final List<double> energyPeakTimestampsMs;
  final List<AudioLoudnessBucket> loudnessEnvelopeSummary;
  final double leadingSilenceMs, trailingSilenceMs, peakDbfs;

  Map<String, Object?> toJson() => {
    'available': available,
    if (unavailableReason != null) 'unavailableReason': unavailableReason,
    if (available) ...{
      'totalDurationMs': _round(totalDurationMs),
      'introDurationMs': _round(introDurationMs),
      'leadingSilenceMs': _round(leadingSilenceMs),
      'trailingSilenceMs': _round(trailingSilenceMs),
      'peakDbfs': _round(peakDbfs),
      'silenceIntervals': [for (final r in silenceIntervals) r.toJson()],
      'energyPeakTimestampsMs': [
        for (final t in energyPeakTimestampsMs) _round(t),
      ],
      'loudnessEnvelopeSummary': [
        for (final b in loudnessEnvelopeSummary) b.toJson(),
      ],
    },
  };
}

/// 解码后的单声道/多声道 PCM。
class PcmAudio {
  const PcmAudio({
    required this.samples,
    required this.sampleRate,
    this.channels = 1,
  });

  /// 交错排列的采样，范围 -1..1。
  final Float32List samples;
  final int sampleRate;
  final int channels;

  int get frameCount => channels <= 0 ? 0 : samples.length ~/ channels;

  /// 下混为单声道；多声道取算术平均。
  Float32List toMono() {
    if (channels <= 1) return samples;
    final mono = Float32List(frameCount);
    for (var i = 0; i < mono.length; i++) {
      var sum = 0.0;
      for (var ch = 0; ch < channels; ch++) {
        sum += samples[i * channels + ch];
      }
      mono[i] = sum / channels;
    }
    return mono;
  }
}

/// 外部解码器钩子：MP3/OGG/M4A 等格式在桌面端可由 FFmpeg 等实现注入。
typedef ExternalPcmDecoder =
    Future<PcmAudio?> Function(Uint8List bytes, String? formatHint);

/// 从音频字节中提取结构化声学特征。
///
/// 内置解析 16/24/32 位整型与 32 位浮点 WAV；其他格式交给注入的
/// [ExternalPcmDecoder]，未注入时返回不可用结果。
class AudioFeatureExtractor {
  const AudioFeatureExtractor({
    this.externalDecoder,
    this.silenceThresholdDbfs = -50,
    this.silenceWindowMs = 20,
    this.minSilenceMs = 300,
    this.maxEnergyPeaks = 12,
    this.minPeakSpacingMs = 120,
    this.loudnessBucketCount = 12,
  });

  final ExternalPcmDecoder? externalDecoder;
  final double silenceThresholdDbfs;
  final double silenceWindowMs;
  final double minSilenceMs;
  final int maxEnergyPeaks, loudnessBucketCount;
  final double minPeakSpacingMs;

  /// 是否为 RIFF/WAVE 容器。
  static bool isWav(Uint8List bytes) =>
      bytes.length >= 12 &&
      _ascii(bytes, 0, 4) == 'RIFF' &&
      _ascii(bytes, 8, 4) == 'WAVE';

  Future<AudioAcousticFeatures> analyzeWavBytes(
    Uint8List bytes, {
    double? introDurationMs,
  }) async {
    try {
      final pcm = decodeWav(bytes);
      return analyzePcm(pcm, introDurationMs: introDurationMs);
    } on FormatException catch (e) {
      return AudioAcousticFeatures.unavailable(e.message);
    }
  }

  /// 优先按 WAV 解析；否则尝试外部解码器。
  Future<AudioAcousticFeatures> analyzeBytes(
    Uint8List bytes, {
    String? formatHint,
    double? introDurationMs,
  }) async {
    if (isWav(bytes)) {
      return analyzeWavBytes(bytes, introDurationMs: introDurationMs);
    }
    final decoder = externalDecoder;
    if (decoder == null) {
      final hint = formatHint == null ? '' : '（$formatHint）';
      return AudioAcousticFeatures.unavailable(
        '未提供外部音频解码器$hint：仅内置 WAV 解析，其他格式需桌面端 FFmpeg',
      );
    }
    try {
      final pcm = await decoder(bytes, formatHint);
      if (pcm == null) {
        return const AudioAcousticFeatures.unavailable('外部解码器未能解码该音频');
      }
      return analyzePcm(pcm, introDurationMs: introDurationMs);
    } catch (e) {
      return AudioAcousticFeatures.unavailable('外部解码器失败：$e');
    }
  }

  /// 分析已解码 PCM。
  AudioAcousticFeatures analyzePcm(PcmAudio pcm, {double? introDurationMs}) {
    final sampleRate = pcm.sampleRate;
    if (sampleRate <= 0 || pcm.frameCount == 0) {
      return const AudioAcousticFeatures.unavailable('音频没有可分析的采样');
    }
    final mono = pcm.toMono();
    final totalMs = mono.length * 1000.0 / sampleRate;
    final windowFrames = math.max(
      1,
      (sampleRate * silenceWindowMs / 1000).round(),
    );
    final windows = <double>[]; // 每窗 RMS（线性）
    for (var start = 0; start < mono.length; start += windowFrames) {
      final end = math.min(mono.length, start + windowFrames);
      var sum = 0.0;
      for (var i = start; i < end; i++) {
        sum += mono[i] * mono[i];
      }
      windows.add(math.sqrt(sum / (end - start)));
    }
    final windowMs = windowFrames * 1000.0 / sampleRate;
    final thresholdLinear = math.pow(10, silenceThresholdDbfs / 20).toDouble();

    // 静音区间：逐窗判定后合并相邻窗。
    final silence = <AudioTimeRange>[];
    var runStart = -1;
    for (var i = 0; i <= windows.length; i++) {
      final quiet = i < windows.length && windows[i] < thresholdLinear;
      if (quiet && runStart < 0) runStart = i;
      if (!quiet && runStart >= 0) {
        final startMs = runStart * windowMs;
        final endMs = math.min(totalMs, i * windowMs);
        if (endMs - startMs >= minSilenceMs) {
          silence.add(AudioTimeRange(startMs, endMs));
        }
        runStart = -1;
      }
    }
    var leadingCount = 0;
    while (leadingCount < windows.length &&
        windows[leadingCount] < thresholdLinear) {
      leadingCount++;
    }
    var trailingCount = 0;
    while (trailingCount < windows.length &&
        windows[windows.length - 1 - trailingCount] < thresholdLinear) {
      trailingCount++;
    }
    final leadingSilenceMs = math.min(totalMs, leadingCount * windowMs);
    final trailingSilenceMs = math.min(totalMs, trailingCount * windowMs);

    // 能量峰值：局部极大值按能量降序贪心去重，再按时间排序。
    final candidates = <(int, double)>[];
    for (var i = 1; i < windows.length - 1; i++) {
      final value = windows[i];
      if (value < thresholdLinear) continue;
      if (value >= windows[i - 1] && value >= windows[i + 1]) {
        candidates.add((i, value));
      }
    }
    candidates.sort((a, b) => b.$2.compareTo(a.$2));
    final accepted = <int>[];
    for (final (index, _) in candidates) {
      final centerMs = (index + .5) * windowMs;
      final tooClose = accepted.any(
        (other) => (((other + .5) * windowMs) - centerMs).abs() < minPeakSpacingMs,
      );
      if (tooClose) continue;
      accepted.add(index);
      if (accepted.length >= maxEnergyPeaks) break;
    }
    accepted.sort();
    final peaks = [for (final i in accepted) (i + .5) * windowMs];

    // 响度包络：按时间等分，记录峰值与平均 RMS。
    final buckets = <AudioLoudnessBucket>[];
    final bucketCount = math.max(1, loudnessBucketCount);
    for (var b = 0; b < bucketCount; b++) {
      final startMs = totalMs * b / bucketCount;
      final endMs = totalMs * (b + 1) / bucketCount;
      var peak = 0.0;
      var sumSquares = 0.0;
      var count = 0;
      for (var i = 0; i < windows.length; i++) {
        final center = (i + .5) * windowMs;
        if (center < startMs || center >= endMs) continue;
        peak = math.max(peak, windows[i]);
        sumSquares += windows[i] * windows[i];
        count++;
      }
      final average = count == 0 ? 0.0 : math.sqrt(sumSquares / count);
      buckets.add(
        AudioLoudnessBucket(
          startMs: startMs,
          endMs: endMs,
          peakDbfs: _dbfs(peak),
          averageRmsDbfs: _dbfs(average),
        ),
      );
    }

    return AudioAcousticFeatures(
      available: true,
      totalDurationMs: totalMs,
      introDurationMs: introDurationMs ?? leadingSilenceMs,
      silenceIntervals: silence,
      energyPeakTimestampsMs: peaks,
      loudnessEnvelopeSummary: buckets,
      leadingSilenceMs: leadingSilenceMs,
      trailingSilenceMs: trailingSilenceMs,
      peakDbfs: _dbfs(windows.isEmpty ? 0 : windows.reduce(math.max)),
    );
  }

  /// 解析 RIFF/WAVE（PCM 8/16/24/32 位或 32 位浮点）。
  static PcmAudio decodeWav(Uint8List bytes) {
    if (!isWav(bytes)) throw const FormatException('不是 RIFF/WAVE 文件');
    final data = ByteData.sublistView(bytes);
    int? channels, sampleRate, bits, format;
    Uint8List? pcmBytes;

    var offset = 12;
    while (offset + 8 <= bytes.length) {
      final id = _ascii(bytes, offset, 4);
      final size = data.getUint32(offset + 4, Endian.little);
      final body = offset + 8;
      if (body + size > bytes.length) {
        throw const FormatException('WAV 区块长度超出文件范围');
      }
      if (id == 'fmt ') {
        if (size < 16) throw const FormatException('WAV fmt 区块过短');
        format = data.getUint16(body, Endian.little);
        channels = data.getUint16(body + 2, Endian.little);
        sampleRate = data.getUint32(body + 4, Endian.little);
        bits = data.getUint16(body + 14, Endian.little);
        // WAVE_FORMAT_EXTENSIBLE：子格式 GUID 的前两字节等同 formattag。
        if (format == 0xFFFE && size >= 26) {
          format = data.getUint16(body + 24, Endian.little);
        }
      } else if (id == 'data') {
        pcmBytes = Uint8List.sublistView(bytes, body, body + size);
      }
      offset = body + size + (size.isOdd ? 1 : 0);
    }

    if (channels == null || sampleRate == null || bits == null) {
      throw const FormatException('WAV 缺少 fmt 区块');
    }
    if (channels < 1) throw const FormatException('WAV 声道数无效');
    if (pcmBytes == null) throw const FormatException('WAV 缺少 data 区块');

    final samples = _pcmToFloat(pcmBytes, bits, format ?? 1);
    return PcmAudio(
      samples: samples,
      sampleRate: sampleRate,
      channels: channels,
    );
  }

  static Float32List _pcmToFloat(Uint8List bytes, int bits, int format) {
    final data = ByteData.sublistView(bytes);
    if (format == 3 && bits == 32) {
      final out = Float32List(bytes.length ~/ 4);
      for (var i = 0; i < out.length; i++) {
        out[i] = data.getFloat32(i * 4, Endian.little);
      }
      return out;
    }
    final bytesPerSample = (bits + 7) ~/ 8;
    if (bytesPerSample <= 0) {
      throw const FormatException('WAV 位深无效');
    }
    final count = bytes.length ~/ bytesPerSample;
    final out = Float32List(count);
    for (var i = 0; i < count; i++) {
      final base = i * bytesPerSample;
      int value;
      switch (bytesPerSample) {
        case 1:
          value = bytes[base] - 128;
          out[i] = value / 128.0;
          continue;
        case 2:
          value = data.getInt16(base, Endian.little);
          out[i] = value / 32768.0;
          continue;
        case 3:
          value =
              bytes[base] |
              (bytes[base + 1] << 8) |
              (bytes[base + 2] << 16);
          if (value & 0x800000 != 0) value -= 0x1000000;
          out[i] = value / 8388608.0;
          continue;
        case 4:
          value = data.getInt32(base, Endian.little);
          out[i] = value / 2147483648.0;
          continue;
        default:
          throw const FormatException('WAV 位深不受支持');
      }
    }
    return out;
  }

  static double _dbfs(double linear) =>
      linear <= 0 ? -120 : 20 * (math.log(linear) / math.ln10);

  static String _ascii(Uint8List bytes, int start, int length) {
    if (start + length > bytes.length) return '';
    return String.fromCharCodes(bytes, start, start + length);
  }
}

double _round(double value) =>
    double.parse(value.toStringAsFixed(2));

/// 便捷入口：从 WAV 字节直接得到 JSON 友好特征，供工具层使用。
Future<Map<String, Object?>> describeWavBytes(
  Uint8List bytes, {
  double? introDurationMs,
  AudioFeatureExtractor extractor = const AudioFeatureExtractor(),
}) async {
  final features = await extractor.analyzeWavBytes(
    bytes,
    introDurationMs: introDurationMs,
  );
  return features.toJson();
}

/// 把浮点 PCM 编码为 16 位 WAV（测试与轻量预览共用）。
Uint8List encodePcm16Wav(Float32List samples, {int sampleRate = 48000}) {
  final channels = 1;
  final pcmBytes = samples.length * 2;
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
  data.setUint16(20, 1, Endian.little);
  data.setUint16(22, channels, Endian.little);
  data.setUint32(24, sampleRate, Endian.little);
  data.setUint32(28, sampleRate * channels * 2, Endian.little);
  data.setUint16(32, channels * 2, Endian.little);
  data.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  data.setUint32(40, pcmBytes, Endian.little);
  for (var i = 0; i < samples.length; i++) {
    final value = (samples[i].clamp(-1.0, 1.0) * 32767).round();
    data.setInt16(44 + i * 2, value, Endian.little);
  }
  return out;
}

/// 调试辅助：把特征摘要编码成单行 JSON。
String encodeFeaturesJson(AudioAcousticFeatures features) =>
    jsonEncode(features.toJson());

/// 标准 LRC 同步歌词解析器。
///
/// 支持 `[mm:ss.xx]`、`[mm:ss.xxx]`、`[mm:ss]`、单行多时间戳展开、
/// `[offset:±ms]` 偏移调整，以及同时间戳双语歌词合并。
library;

class LrcLine {
  const LrcLine({required this.timestamp, required this.text});

  final Duration timestamp;
  final String text;
}

class LrcDocument {
  const LrcDocument({required this.lines});

  static const empty = LrcDocument(lines: []);

  final List<LrcLine> lines;

  bool get isEmpty => lines.isEmpty;
  bool get isNotEmpty => lines.isNotEmpty;

  /// 根据当前播放位置二分定位高亮歌词索引；尚未到达首句时返回 -1。
  int activeIndexAt(Duration position) {
    if (lines.isEmpty || position < lines.first.timestamp) return -1;
    var low = 0;
    var high = lines.length - 1;
    while (low <= high) {
      final mid = (low + high) >> 1;
      final cmp = lines[mid].timestamp.compareTo(position);
      if (cmp <= 0) {
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return high;
  }

  static final _timeTagPattern = RegExp(
    r'\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]',
  );
  static final _offsetTagPattern = RegExp(
    r'\[offset:\s*([+-]?\d+)\s*\]',
    caseSensitive: false,
  );
  static final _metaTagPattern = RegExp(r'^\[[a-zA-Z]+:.*\]$');

  static LrcDocument parse(String raw) {
    if (raw.trim().isEmpty) return empty;
    final cleaned = raw.startsWith('\uFEFF') ? raw.substring(1) : raw;
    final rawLines = cleaned.split(RegExp(r'\r\n|\r|\n'));
    var offsetMs = 0;

    for (final line in rawLines) {
      final offsetMatch = _offsetTagPattern.firstMatch(line.trim());
      if (offsetMatch != null) {
        offsetMs = int.tryParse(offsetMatch.group(1) ?? '') ?? 0;
      }
    }

    final entries = <({int ms, int order, String text})>[];
    var order = 0;

    for (final rawLine in rawLines) {
      final trimmed = rawLine.trim();
      if (trimmed.isEmpty) continue;
      final matches = _timeTagPattern.allMatches(trimmed).toList();
      if (matches.isEmpty) {
        if (_metaTagPattern.hasMatch(trimmed)) continue;
        continue;
      }
      final lyricText = trimmed.replaceAll(_timeTagPattern, '').trim();
      if (lyricText.isEmpty) continue;

      for (final m in matches) {
        final minutes = int.tryParse(m.group(1) ?? '') ?? 0;
        final seconds = int.tryParse(m.group(2) ?? '') ?? 0;
        final fracRaw = m.group(3);
        var millis = 0;
        if (fracRaw != null && fracRaw.isNotEmpty) {
          if (fracRaw.length == 1) {
            millis = (int.tryParse(fracRaw) ?? 0) * 100;
          } else if (fracRaw.length == 2) {
            millis = (int.tryParse(fracRaw) ?? 0) * 10;
          } else {
            millis = int.tryParse(fracRaw.substring(0, 3)) ?? 0;
          }
        }
        final totalMs = (minutes * 60 + seconds) * 1000 + millis + offsetMs;
        entries.add((
          ms: totalMs < 0 ? 0 : totalMs,
          order: order++,
          text: lyricText,
        ));
      }
    }

    if (entries.isEmpty) return empty;
    entries.sort((a, b) {
      final cmp = a.ms.compareTo(b.ms);
      return cmp != 0 ? cmp : a.order.compareTo(b.order);
    });

    // 同时间戳合并（如英文原词 + 中文译文共享同一时间戳）。
    final merged = <LrcLine>[];
    for (final item in entries) {
      if (merged.isNotEmpty &&
          merged.last.timestamp.inMilliseconds == item.ms) {
        final prev = merged.last;
        if (prev.text != item.text) {
          merged[merged.length - 1] = LrcLine(
            timestamp: prev.timestamp,
            text: '${prev.text}\n${item.text}',
          );
        }
      } else {
        merged.add(
          LrcLine(
            timestamp: Duration(milliseconds: item.ms),
            text: item.text,
          ),
        );
      }
    }

    return LrcDocument(lines: List.unmodifiable(merged));
  }
}

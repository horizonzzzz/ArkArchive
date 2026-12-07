import 'dart:convert';
import 'dart:typed_data';

/// 索引收录的剧情文本类型。
enum StoryLineType {
  dialogue(0, '对白'),
  narration(1, '旁白'),
  decision(2, '选项'),
  subtitle(3, '字幕'),
  sticker(4, '贴纸');

  const StoryLineType(this.code, this.label);
  final int code;
  final String label;

  static StoryLineType fromCode(int code) => switch (code) {
    0 => StoryLineType.dialogue,
    1 => StoryLineType.narration,
    2 => StoryLineType.decision,
    3 => StoryLineType.subtitle,
    4 => StoryLineType.sticker,
    _ => throw FormatException('未知文本类型码：$code'),
  };
}

/// 索引包格式版本；变更二进制布局时递增。
const int storyIndexFormatVersion = 1;

/// 默认分片参数：每 24 篇剧情一个文本分片，倒排表按 32 个有序范围桶切分。
const int defaultStoriesPerChunk = 24;
const int defaultPostingBucketCount = 32;

/// 清洗脚本文本中的富文本标签（如 `<color=#...>...</color>`、`<i>`）并规范化空白。
String cleanStoryText(String raw) {
  if (raw.isEmpty) return '';
  final withoutTags = raw.replaceAll(_richTextTagPattern, '');
  return withoutTags
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll(r'\n', ' ')
      .replaceAll('\n', ' ')
      .replaceAll(_multiSpacePattern, ' ')
      .trim();
}

final RegExp _richTextTagPattern = RegExp(r'</?[a-zA-Z][^>]*>');
final RegExp _multiSpacePattern = RegExp(r'\s+');

/// 规范化查询/索引文本：全角字母数字转半角，英文字母转小写。
/// 绝大多数中文台词不含大写 ASCII 或全角字母，先快速探测可实现零分配返回。
String normalizeForSearch(String input) {
  if (input.isEmpty) return '';
  final units = input.codeUnits;
  var needsChange = false;
  for (var i = 0; i < units.length; i++) {
    final code = units[i];
    if ((code >= 0x41 && code <= 0x5A) ||
        (code >= 0xFF01 && code <= 0xFF5E) ||
        code == 0x3000) {
      needsChange = true;
      break;
    }
  }
  if (!needsChange) return input;
  final buffer = StringBuffer();
  for (var i = 0; i < units.length; i++) {
    var code = units[i];
    if (code >= 0xFF01 && code <= 0xFF5E) {
      code -= 0xFEE0;
    } else if (code == 0x3000) {
      code = 0x20;
    }
    if (code >= 0x41 && code <= 0x5A) {
      code += 0x20;
    }
    buffer.writeCharCode(code);
  }
  return buffer.toString();
}

/// 判断是否为 CJK 统一表意文字（含扩展 A 及常用假名/谚文）。
bool isCjkCodeUnit(int code) {
  return (code >= 0x4E00 && code <= 0x9FFF) ||
      (code >= 0x3400 && code <= 0x4DBF) ||
      (code >= 0x3040 && code <= 0x30FF) ||
      (code >= 0xAC00 && code <= 0xD7AF);
}

bool isAsciiAlnum(int code) {
  return (code >= 0x30 && code <= 0x39) || (code >= 0x61 && code <= 0x7A);
}

/// 将文本切分为用于倒排索引的 token 集合：
/// - 连续 CJK 字符按相邻 2-gram 切分；
/// - 连续 ASCII 字母/数字作为完整词元（保留单字符如 `w`，便于检索代号）。
Set<String> tokenizeForIndex(String text) {
  final normalized = normalizeForSearch(text);
  final tokens = <String>{};
  final units = normalized.codeUnits;
  var i = 0;
  while (i < units.length) {
    final code = units[i];
    if (isCjkCodeUnit(code)) {
      final start = i;
      while (i < units.length && isCjkCodeUnit(units[i])) {
        i++;
      }
      final length = i - start;
      if (length >= 2) {
        for (var j = start; j < i - 1; j++) {
          tokens.add(normalized.substring(j, j + 2));
        }
      }
    } else if (isAsciiAlnum(code)) {
      final start = i;
      while (i < units.length && isAsciiAlnum(units[i])) {
        i++;
      }
      tokens.add(normalized.substring(start, i));
    } else {
      i++;
    }
  }
  return tokens;
}

/// 按首码元将 token 映射到倒排桶：
/// 同首字的 CJK bigram 聚集在同一桶内，显著提升 gzip 前缀压缩率。
int postingBucketOf(String token, int bucketCount) {
  if (token.isEmpty) return 0;
  final first = token.codeUnitAt(0);
  return first % bucketCount;
}

/// 幕次元信息（常驻内存）。
class IndexedStoryMeta {
  const IndexedStoryMeta({
    required this.storyId,
    required this.path,
    required this.groupType,
    required this.chapter,
    required this.code,
    required this.name,
    required this.tag,
    required this.scriptHash,
    required this.chunkId,
    required this.lineCount,
  });

  final int storyId;
  final String path;
  final String groupType;
  final String chapter;
  final String code;
  final String name;
  final String tag;
  final String scriptHash;
  final int chunkId;
  final int lineCount;

  String get displayTitle {
    final parts = <String>[
      if (code.isNotEmpty) code,
      if (name.isNotEmpty) name,
      if (tag.isNotEmpty) tag,
    ];
    return parts.isEmpty ? path : parts.join(' ');
  }

  Map<String, dynamic> toJson() => {
    'id': storyId,
    'path': path,
    'group': groupType,
    'chapter': chapter,
    'code': code,
    'name': name,
    'tag': tag,
    'hash': scriptHash,
    'chunk': chunkId,
    'lines': lineCount,
  };

  factory IndexedStoryMeta.fromJson(Map<String, dynamic> json) {
    return IndexedStoryMeta(
      storyId: json['id'] as int,
      path: json['path'] as String,
      groupType: json['group'] as String? ?? '',
      chapter: json['chapter'] as String? ?? '',
      code: json['code'] as String? ?? '',
      name: json['name'] as String? ?? '',
      tag: json['tag'] as String? ?? '',
      scriptHash: json['hash'] as String? ?? '',
      chunkId: json['chunk'] as int,
      lineCount: json['lines'] as int,
    );
  }
}

/// 全局说话人词典条目。
class SpeakerEntry {
  const SpeakerEntry({
    required this.id,
    required this.rawName,
    this.personId,
  });

  final int id;
  final String rawName;
  final String? personId;

  Map<String, dynamic> toJson() => {
    'name': rawName,
    if (personId != null) 'pid': personId,
  };

  factory SpeakerEntry.fromJson(int id, Map<String, dynamic> json) {
    return SpeakerEntry(
      id: id,
      rawName: json['name'] as String,
      personId: json['pid'] as String?,
    );
  }
}

/// 索引包元数据头。
class StoryIndexMeta {
  const StoryIndexMeta({
    required this.version,
    required this.bucketCount,
    required this.storiesPerChunk,
    required this.stories,
    required this.speakers,
    this.personStories = const {},
  });

  final int version;
  final int bucketCount;
  final int storiesPerChunk;
  final List<IndexedStoryMeta> stories;
  final List<SpeakerEntry> speakers;

  /// `personId -> 该人物有发言的有序 storyId 列表`，用于人物筛选前置剪枝。
  final Map<String, List<int>> personStories;

  Map<String, dynamic> toJson() => {
    'v': version,
    'buckets': bucketCount,
    'perChunk': storiesPerChunk,
    'stories': stories.map((s) => s.toJson()).toList(),
    'speakers': speakers.map((s) => s.toJson()).toList(),
    if (personStories.isNotEmpty)
      'personStories': {
        for (final entry in personStories.entries)
          entry.key: _deltaEncode(entry.value),
      },
  };

  factory StoryIndexMeta.fromJson(Map<String, dynamic> json) {
    final version = json['v'] as int;
    if (version != storyIndexFormatVersion) {
      throw FormatException('不支持的索引格式版本：$version');
    }
    final rawStories = json['stories'] as List<dynamic>;
    final rawSpeakers = json['speakers'] as List<dynamic>;
    final rawPersonStories =
        json['personStories'] as Map<String, dynamic>? ?? const {};
    return StoryIndexMeta(
      version: version,
      bucketCount: json['buckets'] as int,
      storiesPerChunk: json['perChunk'] as int,
      stories: [
        for (final item in rawStories)
          IndexedStoryMeta.fromJson(item as Map<String, dynamic>),
      ],
      speakers: [
        for (var i = 0; i < rawSpeakers.length; i++)
          SpeakerEntry.fromJson(i, rawSpeakers[i] as Map<String, dynamic>),
      ],
      personStories: {
        for (final entry in rawPersonStories.entries)
          entry.key: _deltaDecode(
            (entry.value as List<dynamic>).cast<int>(),
          ),
      },
    );
  }
}

List<int> _deltaEncode(List<int> sortedIds) {
  final out = List<int>.filled(sortedIds.length, 0);
  var prev = 0;
  for (var i = 0; i < sortedIds.length; i++) {
    out[i] = sortedIds[i] - prev;
    prev = sortedIds[i];
  }
  return out;
}

List<int> _deltaDecode(List<int> deltas) {
  final out = List<int>.filled(deltas.length, 0);
  var prev = 0;
  for (var i = 0; i < deltas.length; i++) {
    prev += deltas[i];
    out[i] = prev;
  }
  return out;
}

/// 单条可检索文本记录。
class IndexedLine {
  const IndexedLine({
    required this.commandIndex,
    required this.line,
    required this.type,
    required this.speakerId,
    required this.text,
  });

  final int commandIndex;
  final int line;
  final StoryLineType type;

  /// 全局说话人词典索引；-1 表示无说话人。
  final int speakerId;
  final String text;
}

/// 文本分片内的单篇剧情记录。
class IndexedStoryBlock {
  const IndexedStoryBlock({required this.storyId, required this.lines});
  final int storyId;
  final List<IndexedLine> lines;
}

/// 轻量无符号 Varint 写入器。
class BinaryWriter {
  final BytesBuilder _builder = BytesBuilder(copy: false);

  void writeVarint(int value) {
    if (value < 0) {
      throw ArgumentError.value(value, 'value', 'Varint 不接受负数');
    }
    var v = value;
    while (v >= 0x80) {
      _builder.addByte((v & 0x7F) | 0x80);
      v >>= 7;
    }
    _builder.addByte(v);
  }

  void writeByte(int byte) => _builder.addByte(byte & 0xFF);

  void writeString(String value) {
    final bytes = utf8.encode(value);
    writeVarint(bytes.length);
    _builder.add(bytes);
  }

  Uint8List takeBytes() => _builder.takeBytes();
}

/// 轻量无符号 Varint 读取器。
class BinaryReader {
  BinaryReader(this.bytes);
  final Uint8List bytes;
  int offset = 0;

  bool get isEof => offset >= bytes.length;

  int readByte() {
    if (offset >= bytes.length) {
      throw const FormatException('二进制数据意外结束');
    }
    return bytes[offset++];
  }

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (true) {
      final byte = readByte();
      result |= (byte & 0x7F) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
      if (shift > 56) {
        throw const FormatException('Varint 溢出');
      }
    }
  }

  String readString() {
    final length = readVarint();
    if (offset + length > bytes.length) {
      throw const FormatException('字符串长度越界');
    }
    final value = utf8.decode(bytes.sublist(offset, offset + length));
    offset += length;
    return value;
  }
}

/// 编码文本分片（未压缩原始二进制，外层由调用方负责 gzip 压缩）。
Uint8List encodeStoryChunk(List<IndexedStoryBlock> blocks) {
  final writer = BinaryWriter();
  writer.writeVarint(storyIndexFormatVersion);
  writer.writeVarint(blocks.length);
  for (final block in blocks) {
    writer.writeVarint(block.storyId);
    writer.writeVarint(block.lines.length);
    var prevCmd = 0;
    var prevLine = 0;
    for (final item in block.lines) {
      final cmdDelta = item.commandIndex - prevCmd;
      final lineDelta = item.line - prevLine;
      prevCmd = item.commandIndex;
      prevLine = item.line;
      writer.writeVarint(cmdDelta);
      writer.writeVarint(lineDelta);
      final hasSpeaker = item.speakerId >= 0;
      final flags = (item.type.code & 0x07) | (hasSpeaker ? 0x08 : 0);
      writer.writeByte(flags);
      if (hasSpeaker) {
        writer.writeVarint(item.speakerId);
      }
      writer.writeString(item.text);
    }
  }
  return writer.takeBytes();
}

/// 解码文本分片，返回 `storyId -> IndexedStoryBlock` 映射。
Map<int, IndexedStoryBlock> decodeStoryChunk(Uint8List bytes) {
  final reader = BinaryReader(bytes);
  final version = reader.readVarint();
  if (version != storyIndexFormatVersion) {
    throw FormatException('不支持的文本分片版本：$version');
  }
  final blockCount = reader.readVarint();
  final result = <int, IndexedStoryBlock>{};
  for (var b = 0; b < blockCount; b++) {
    final storyId = reader.readVarint();
    final lineCount = reader.readVarint();
    final lines = <IndexedLine>[];
    var prevCmd = 0;
    var prevLine = 0;
    for (var i = 0; i < lineCount; i++) {
      prevCmd += reader.readVarint();
      prevLine += reader.readVarint();
      final flags = reader.readByte();
      final type = StoryLineType.fromCode(flags & 0x07);
      final hasSpeaker = (flags & 0x08) != 0;
      final speakerId = hasSpeaker ? reader.readVarint() : -1;
      final text = reader.readString();
      lines.add(
        IndexedLine(
          commandIndex: prevCmd,
          line: prevLine,
          type: type,
          speakerId: speakerId,
          text: text,
        ),
      );
    }
    result[storyId] = IndexedStoryBlock(storyId: storyId, lines: lines);
  }
  return result;
}

/// 编码单个倒排桶：`token -> 有序 storyId 列表（Delta + Varint 压缩）`。
Uint8List encodePostingBucket(Map<String, List<int>> postings) {
  final keys = postings.keys.toList()..sort();
  final writer = BinaryWriter();
  writer.writeVarint(storyIndexFormatVersion);
  writer.writeVarint(keys.length);
  for (final token in keys) {
    writer.writeString(token);
    final ids = postings[token]!;
    writer.writeVarint(ids.length);
    var prev = 0;
    for (final id in ids) {
      writer.writeVarint(id - prev);
      prev = id;
    }
  }
  return writer.takeBytes();
}

/// 解码单个倒排桶。
Map<String, List<int>> decodePostingBucket(Uint8List bytes) {
  final reader = BinaryReader(bytes);
  final version = reader.readVarint();
  if (version != storyIndexFormatVersion) {
    throw FormatException('不支持的倒排桶版本：$version');
  }
  final tokenCount = reader.readVarint();
  final result = <String, List<int>>{};
  for (var t = 0; t < tokenCount; t++) {
    final token = reader.readString();
    final count = reader.readVarint();
    final ids = List<int>.filled(count, 0);
    var prev = 0;
    for (var i = 0; i < count; i++) {
      prev += reader.readVarint();
      ids[i] = prev;
    }
    result[token] = ids;
  }
  return result;
}

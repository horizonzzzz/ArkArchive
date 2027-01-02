import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:arknights_story_player/app/story_index/story_index_format.dart';

/// 扩展档案倒排索引格式版本。
const int loreExtraIndexFormatVersion = 1;

/// 扩展档案来源类型。
enum LoreExtraSourceType {
  module('module', '干员模组'),
  voice('voice', '干员语音'),
  skin('skin', '干员时装'),
  roguelike('roguelike', '集成战略');

  const LoreExtraSourceType(this.code, this.label);
  final String code;
  final String label;

  static LoreExtraSourceType? tryParse(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'module' => LoreExtraSourceType.module,
      'voice' => LoreExtraSourceType.voice,
      'skin' => LoreExtraSourceType.skin,
      'roguelike' => LoreExtraSourceType.roguelike,
      _ => null,
    };
  }
}

/// 清洗游戏富文本标记（如 `<@...>...</>`、`<color=...>...</color>`、`<i>`），保留段落换行。
String cleanLoreRichText(String raw) {
  if (raw.isEmpty) return '';
  var text = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  text = text.replaceAll(r'\n', '\n');
  text = text.replaceAll(RegExp(r'<(?:@[^>]*|/)>'), '');
  text = text.replaceAll(RegExp(r'</?(?:color|i|b|size)\b[^>]*>', caseSensitive: false), '');
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return text.trim();
}

/// 扩展档案索引中的单条可检索文档。
class LoreExtraDoc {
  const LoreExtraDoc({
    required this.docId,
    required this.source,
    required this.entryId,
    required this.title,
    required this.text,
    this.subtitle = '',
    this.subType = '',
    this.personId = '',
    this.personName = '',
    this.formId = '',
    this.topicId = '',
    this.topicName = '',
  });

  final int docId;
  final LoreExtraSourceType source;
  final String entryId;
  final String title;
  final String text;
  final String subtitle;
  final String subType;
  final String personId;
  final String personName;
  final String formId;
  final String topicId;
  final String topicName;
}

/// 紧凑的扩展档案倒排索引：以 GZip JSON 存储，支持快速加载与多词/短语/排除过滤。
class LoreExtraSearchIndex {
  LoreExtraSearchIndex({
    required this.version,
    required this.docs,
    required this.postings,
    required this.personDocs,
  });

  final int version;
  final List<LoreExtraDoc> docs;

  /// `token -> 有序 docId 列表`
  final Map<String, List<int>> postings;

  /// `personId -> 有序 docId 列表`
  final Map<String, List<int>> personDocs;

  /// 从文档列表直接构建内存索引。
  factory LoreExtraSearchIndex.build(List<LoreExtraDoc> rawDocs) {
    final docs = <LoreExtraDoc>[];
    final postings = <String, List<int>>{};
    final personDocs = <String, List<int>>{};
    for (var i = 0; i < rawDocs.length; i++) {
      final raw = rawDocs[i];
      final doc = LoreExtraDoc(
        docId: i,
        source: raw.source,
        entryId: raw.entryId,
        title: raw.title,
        text: raw.text,
        subtitle: raw.subtitle,
        subType: raw.subType,
        personId: raw.personId,
        personName: raw.personName,
        formId: raw.formId,
        topicId: raw.topicId,
        topicName: raw.topicName,
      );
      docs.add(doc);
      if (doc.personId.isNotEmpty) {
        personDocs.putIfAbsent(doc.personId, () => <int>[]).add(i);
      }
      final combined = [
        doc.personName,
        doc.topicName,
        doc.title,
        doc.subtitle,
        doc.text,
      ].where((part) => part.isNotEmpty).join(' ');
      for (final token in tokenizeForIndex(combined)) {
        postings.putIfAbsent(token, () => <int>[]).add(i);
      }
    }
    return LoreExtraSearchIndex(
      version: loreExtraIndexFormatVersion,
      docs: docs,
      postings: postings,
      personDocs: personDocs,
    );
  }

  static List<int> _deltaEncode(List<int> ids) {
    if (ids.isEmpty) return const <int>[];
    final out = List<int>.filled(ids.length, 0);
    var prev = 0;
    for (var i = 0; i < ids.length; i++) {
      out[i] = ids[i] - prev;
      prev = ids[i];
    }
    return out;
  }

  static List<int> _deltaDecode(List<dynamic> deltas) {
    if (deltas.isEmpty) return const <int>[];
    final out = List<int>.filled(deltas.length, 0);
    var current = 0;
    for (var i = 0; i < deltas.length; i++) {
      current += (deltas[i] as num).toInt();
      out[i] = current;
    }
    return out;
  }

  Uint8List encodeCompressed() {
    final people = <List<String>>[];
    final personIndex = <String, int>{};
    final topics = <List<String>>[];
    final topicIndex = <String, int>{};

    int internPerson(String id, String name) {
      if (id.isEmpty) return -1;
      return personIndex.putIfAbsent(id, () {
        final idx = people.length;
        people.add([id, name]);
        return idx;
      });
    }

    int internTopic(String id, String name) {
      if (id.isEmpty) return -1;
      return topicIndex.putIfAbsent(id, () {
        final idx = topics.length;
        topics.add([id, name]);
        return idx;
      });
    }

    final encodedDocs = <List<Object>>[
      for (final doc in docs)
        <Object>[
          doc.source.index,
          internPerson(doc.personId, doc.personName),
          doc.formId,
          internTopic(doc.topicId, doc.topicName),
          doc.subType,
          doc.entryId,
          doc.title,
          doc.subtitle,
          doc.text,
        ],
    ];

    final sortedTokens = postings.keys.toList()..sort();
    final encodedPostings = <String, List<int>>{
      for (final token in sortedTokens) token: _deltaEncode(postings[token]!),
    };
    final sortedPeople = personDocs.keys.toList()..sort();
    final encodedPersonDocs = <String, List<int>>{
      for (final pid in sortedPeople) pid: _deltaEncode(personDocs[pid]!),
    };

    final payload = <String, Object>{
      'v': version,
      'people': people,
      'topics': topics,
      'docs': encodedDocs,
      'postings': encodedPostings,
      'personDocs': encodedPersonDocs,
    };
    return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(payload))));
  }

  factory LoreExtraSearchIndex.decodeCompressed(Uint8List bytes) {
    final raw = jsonDecode(utf8.decode(gzip.decode(bytes)));
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('扩展档案索引格式无效');
    }
    final version = (raw['v'] as num?)?.toInt() ?? 0;
    if (version != loreExtraIndexFormatVersion) {
      throw FormatException('不支持的扩展档案索引版本：$version');
    }
    final peopleRaw = raw['people'] as List? ?? const [];
    final people = <List<String>>[
      for (final item in peopleRaw)
        [
          (item as List)[0] as String? ?? '',
          item.length > 1 ? (item[1] as String? ?? '') : '',
        ],
    ];
    final topicsRaw = raw['topics'] as List? ?? const [];
    final topics = <List<String>>[
      for (final item in topicsRaw)
        [
          (item as List)[0] as String? ?? '',
          item.length > 1 ? (item[1] as String? ?? '') : '',
        ],
    ];
    final docsRaw = raw['docs'] as List? ?? const [];
    final docs = <LoreExtraDoc>[];
    for (var i = 0; i < docsRaw.length; i++) {
      final row = docsRaw[i] as List;
      final sourceIdx = (row[0] as num).toInt();
      if (sourceIdx < 0 || sourceIdx >= LoreExtraSourceType.values.length) {
        throw FormatException('未知的扩展档案来源码：$sourceIdx');
      }
      final personIdx = (row[1] as num).toInt();
      final topicIdx = (row[3] as num).toInt();
      final person = personIdx >= 0 && personIdx < people.length
          ? people[personIdx]
          : const ['', ''];
      final topic = topicIdx >= 0 && topicIdx < topics.length
          ? topics[topicIdx]
          : const ['', ''];
      docs.add(
        LoreExtraDoc(
          docId: i,
          source: LoreExtraSourceType.values[sourceIdx],
          personId: person[0],
          personName: person[1],
          formId: row[2] as String? ?? '',
          topicId: topic[0],
          topicName: topic[1],
          subType: row[4] as String? ?? '',
          entryId: row[5] as String? ?? '',
          title: row[6] as String? ?? '',
          subtitle: row[7] as String? ?? '',
          text: row[8] as String? ?? '',
        ),
      );
    }

    final postingsRaw = raw['postings'] as Map<String, dynamic>? ?? const {};
    final postings = <String, List<int>>{
      for (final entry in postingsRaw.entries)
        entry.key: _deltaDecode(entry.value as List),
    };
    final personDocsRaw =
        raw['personDocs'] as Map<String, dynamic>? ?? const {};
    final personDocs = <String, List<int>>{
      for (final entry in personDocsRaw.entries)
        entry.key: _deltaDecode(entry.value as List),
    };

    return LoreExtraSearchIndex(
      version: version,
      docs: docs,
      postings: postings,
      personDocs: personDocs,
    );
  }
}

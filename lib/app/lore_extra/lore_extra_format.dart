import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:arknights_story_player/app/story_index/story_index_format.dart';

/// 扩展档案倒排索引格式版本。
/// - v1：单 `personId`、无 `formName`；
/// - v2：支持 `formName`、小队多成员 `personIds` 与无损展示名。
const int loreExtraIndexFormatVersion = 2;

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
    this.personIds = const <String>[],
    this.formId = '',
    this.formName = '',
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

  /// 文档关联的全部人物 ID（多成员小队可包含多个 ID，单人物文档可为空以回退到 [personId]）。
  final List<String> personIds;
  final String formId;

  /// 形态/异格显示名（如「假日威龙陈」「阿米娅(近卫)」），用于异格检索与结果区分。
  final String formName;
  final String topicId;
  final String topicName;

  /// 返回去重保序的全部关联人物 ID。
  List<String> get effectivePersonIds {
    if (personIds.isEmpty) {
      return personId.isEmpty ? const <String>[] : <String>[personId];
    }
    if (personId.isEmpty || personIds.contains(personId)) {
      return personIds;
    }
    return <String>[personId, ...personIds];
  }

  bool matchesPerson(String targetPersonId) {
    if (targetPersonId.isEmpty) return true;
    return personId == targetPersonId || personIds.contains(targetPersonId);
  }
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
      final uniquePids = <String>[];
      final seenPids = <String>{};
      for (final pid in [
        if (raw.personId.isNotEmpty) raw.personId,
        ...raw.personIds,
      ]) {
        if (pid.isNotEmpty && seenPids.add(pid)) {
          uniquePids.add(pid);
        }
      }
      final primaryPid = uniquePids.isNotEmpty ? uniquePids.first : '';
      final doc = LoreExtraDoc(
        docId: i,
        source: raw.source,
        entryId: raw.entryId,
        title: raw.title,
        text: raw.text,
        subtitle: raw.subtitle,
        subType: raw.subType,
        personId: primaryPid,
        personName: raw.personName,
        personIds: List<String>.unmodifiable(uniquePids),
        formId: raw.formId,
        formName: raw.formName,
        topicId: raw.topicId,
        topicName: raw.topicName,
      );
      docs.add(doc);
      for (final pid in uniquePids) {
        personDocs.putIfAbsent(pid, () => <int>[]).add(i);
      }
      final combined = [
        doc.personName,
        doc.formName,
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
      final existing = personIndex[id];
      if (existing != null) {
        if (people[existing][1].isEmpty && name.isNotEmpty) {
          people[existing][1] = name;
        }
        return existing;
      }
      final idx = people.length;
      people.add([id, name]);
      personIndex[id] = idx;
      return idx;
    }

    int internTopic(String id, String name) {
      if (id.isEmpty) return -1;
      return topicIndex.putIfAbsent(id, () {
        final idx = topics.length;
        topics.add([id, name]);
        return idx;
      });
    }

    final encodedDocs = <List<Object>>[];
    for (final doc in docs) {
      final pids = doc.effectivePersonIds;
      final primaryPid = pids.isNotEmpty ? pids.first : '';
      // 多人小队（如「泥岩 / 华法琳 / 红豆」）不覆盖单人物表项中的本名，通过独立 override 字段无损保存。
      final isMultiPerson = pids.length > 1;
      final primaryIdx = internPerson(
        primaryPid,
        isMultiPerson ? '' : doc.personName,
      );
      final allPersonIndices = isMultiPerson
          ? <int>[for (final pid in pids) internPerson(pid, '')]
          : const <int>[];
      final storedPrimaryName = primaryIdx >= 0 ? people[primaryIdx][1] : '';
      final personNameOverride =
          doc.personName.isNotEmpty && doc.personName != storedPrimaryName
          ? doc.personName
          : '';
      final row = <Object>[
        doc.source.index,
        primaryIdx,
        doc.formId,
        internTopic(doc.topicId, doc.topicName),
        doc.subType,
        doc.entryId,
        doc.title,
        doc.subtitle,
        doc.text,
        if (doc.formName.isNotEmpty ||
            allPersonIndices.isNotEmpty ||
            personNameOverride.isNotEmpty)
          doc.formName,
        if (allPersonIndices.isNotEmpty || personNameOverride.isNotEmpty)
          allPersonIndices,
        if (personNameOverride.isNotEmpty) personNameOverride,
      ];
      encodedDocs.add(row);
    }

    final sortedTokens = postings.keys.toList()..sort();
    final encodedPostings = <String, List<int>>{
      for (final token in sortedTokens) token: _deltaEncode(postings[token]!),
    };
    final sortedPeople = personDocs.keys.toList()..sort();
    final encodedPersonDocs = <String, List<int>>{
      for (final pid in sortedPeople) pid: _deltaEncode(personDocs[pid]!),
    };

    final payload = <String, Object>{
      'v': loreExtraIndexFormatVersion,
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
    if (version != 1 && version != loreExtraIndexFormatVersion) {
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
      final formName = row.length > 9 ? (row[9] as String? ?? '') : '';
      final rawPersonIndices = row.length > 10 ? row[10] : null;
      final personIds = <String>[];
      if (rawPersonIndices is List && rawPersonIndices.isNotEmpty) {
        for (final idxRaw in rawPersonIndices) {
          final idx = (idxRaw as num).toInt();
          if (idx >= 0 && idx < people.length && people[idx][0].isNotEmpty) {
            personIds.add(people[idx][0]);
          }
        }
      } else if (person[0].isNotEmpty) {
        personIds.add(person[0]);
      }
      final nameOverride = row.length > 11 ? (row[11] as String? ?? '') : '';
      docs.add(
        LoreExtraDoc(
          docId: i,
          source: LoreExtraSourceType.values[sourceIdx],
          personId: person[0],
          personName: nameOverride.isNotEmpty ? nameOverride : person[1],
          personIds: List<String>.unmodifiable(personIds),
          formId: row[2] as String? ?? '',
          formName: formName,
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

import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;

Map<String, dynamic> _obj(Object? value) {
  if (value is! Map<String, dynamic>) {
    throw const FormatException('集成战略档案结构无效');
  }
  return value;
}

List<Map<String, dynamic>> _objs(Object? value) =>
    (value as List? ?? const []).map(_obj).toList();
String _str(Map<String, dynamic> json, String key) =>
    json[key] as String? ?? '';
int _int(Map<String, dynamic> json, String key) =>
    (json[key] as num?)?.toInt() ?? 0;

class RoguelikeTopicSummary {
  RoguelikeTopicSummary.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      name = _str(json, 'name'),
      lineText = _str(json, 'lineText'),
      relicCount = _int(json, 'relicCount'),
      squadCount = _int(json, 'squadCount'),
      endingCount = _int(json, 'endingCount'),
      file = _str(json, 'file');

  final String id, name, lineText, file;
  final int relicCount, squadCount, endingCount;
}

class RoguelikeIndex {
  RoguelikeIndex.fromJson(Map<String, dynamic> json)
    : topics = _objs(json['topics'])
          .map(RoguelikeTopicSummary.fromJson)
          .toList(growable: false);

  final List<RoguelikeTopicSummary> topics;
}

class RoguelikeRelic {
  RoguelikeRelic.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      orderId = _str(json, 'orderId'),
      name = _str(json, 'name'),
      description = _str(json, 'description'),
      usage = _str(json, 'usage'),
      obtain = _str(json, 'obtain'),
      rarity = _str(json, 'rarity'),
      iconId = _str(json, 'iconId'),
      iconUrl = _str(json, 'iconUrl'),
      verified = json['verified'] == true;

  final String id, orderId, name, description, usage, obtain, rarity;
  final String iconId, iconUrl;
  final bool verified;
}

class RoguelikeSquadMember {
  RoguelikeSquadMember.fromJson(Map<String, dynamic> json)
    : charId = _str(json, 'charId'),
      personId = _str(json, 'personId'),
      name = _str(json, 'name');

  final String charId, personId, name;
}

class RoguelikeChatLine {
  RoguelikeChatLine.fromJson(Map<String, dynamic> json)
    : kind = _str(json, 'kind'),
      speaker = _str(json, 'speaker'),
      personId = _str(json, 'personId'),
      text = _str(json, 'text');

  final String kind, speaker, personId, text;
}

class RoguelikeMonthlyChat {
  RoguelikeMonthlyChat.fromJson(Map<String, dynamic> json)
    : floor = _int(json, 'floor'),
      desc = _str(json, 'desc'),
      storyId = _str(json, 'storyId'),
      lines = _objs(json['lines']).map(RoguelikeChatLine.fromJson).toList();

  final int floor;
  final String desc, storyId;
  final List<RoguelikeChatLine> lines;
}

class RoguelikeMonthlySquad {
  RoguelikeMonthlySquad.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      name = _str(json, 'name'),
      subName = _str(json, 'subName'),
      year = _str(json, 'year'),
      month = _str(json, 'month'),
      description = _str(json, 'description'),
      members = _objs(json['members'])
          .map(RoguelikeSquadMember.fromJson)
          .toList(),
      chats = _objs(json['chats']).map(RoguelikeMonthlyChat.fromJson).toList();

  final String id, name, subName, year, month, description;
  final List<RoguelikeSquadMember> members;
  final List<RoguelikeMonthlyChat> chats;

  String get dateLabel =>
      [year, month].where((s) => s.isNotEmpty).join('-');
}

class RoguelikeEndbookEntry {
  RoguelikeEndbookEntry.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      title = _str(json, 'title'),
      text = _str(json, 'text');

  final String id, title, text;
}

class RoguelikeEnding {
  RoguelikeEnding.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      name = _str(json, 'name'),
      description = _str(json, 'description'),
      changeDesc = _str(json, 'changeDesc'),
      avgId = _str(json, 'avgId'),
      entries = _objs(json['entries'])
          .map(RoguelikeEndbookEntry.fromJson)
          .toList();

  final String id, name, description, changeDesc, avgId;
  final List<RoguelikeEndbookEntry> entries;
}

class RoguelikeTopicDetail {
  RoguelikeTopicDetail.fromJson(Map<String, dynamic> json)
    : id = _str(json, 'id'),
      name = _str(json, 'name'),
      lineText = _str(json, 'lineText'),
      relics = _objs(json['relics']).map(RoguelikeRelic.fromJson).toList(),
      squads = _objs(json['squads'])
          .map(RoguelikeMonthlySquad.fromJson)
          .toList(),
      endings = _objs(json['endings']).map(RoguelikeEnding.fromJson).toList();

  final String id, name, lineText;
  final List<RoguelikeRelic> relics;
  final List<RoguelikeMonthlySquad> squads;
  final List<RoguelikeEnding> endings;
}

/// 读取随包 `assets/lore_extra/roguelike/` 集成战略数据包（按主题 GZip 懒解压缓存）。
class RoguelikeRepository {
  RoguelikeRepository({
    AssetBundle? bundle,
    this.prefix = 'assets/lore_extra/roguelike',
  }) : _bundle = bundle ?? rootBundle;

  final AssetBundle _bundle;
  final String prefix;
  Future<RoguelikeIndex>? _index;
  final Map<String, Future<RoguelikeTopicDetail>> _topics = {};

  Future<RoguelikeIndex> loadIndex({bool reload = false}) {
    if (reload) _index = null;
    return _index ??= _bundle
        .loadString('$prefix/index.json')
        .then((raw) => RoguelikeIndex.fromJson(_obj(jsonDecode(raw))));
  }

  Future<RoguelikeTopicDetail> loadTopic(
    String topicId, {
    bool reload = false,
  }) {
    if (!RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(topicId)) {
      throw FormatException('非法的集成战略主题 ID：$topicId');
    }
    if (reload) _topics.remove(topicId);
    return _topics.putIfAbsent(topicId, () async {
      final data = await _bundle.load('$prefix/$topicId.json.gz');
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final decoded = utf8.decode(Uint8List.fromList(gzip.decode(bytes)));
      return RoguelikeTopicDetail.fromJson(_obj(jsonDecode(decoded)));
    });
  }
}

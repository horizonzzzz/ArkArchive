import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';

import 'artwork.dart';
import 'catalog.dart';

/// 集成战略与扩展档案倒排索引构建器：由 `tool/character_index/build.dart` 统一调用，
/// 避免每次游戏更新需要分别执行多个构建脚本。
class LoreExtraBuildResult {
  LoreExtraBuildResult({
    required this.roguelikeIndex,
    required this.roguelikeTopicFiles,
    required this.searchIndexBytes,
    required this.statistics,
  });

  final Map<String, dynamic> roguelikeIndex;

  /// `topicId -> 未压缩 JSON 对象`（写出时 GZip 压缩为 `<topicId>.json.gz`）。
  final Map<String, Map<String, dynamic>> roguelikeTopicFiles;
  final Uint8List searchIndexBytes;
  final Map<String, dynamic> statistics;
}

/// 解析集成战略月度小队谈话 / 结局图鉴脚本。
/// 兼容两种上游格式：
/// 1) IS#1~IS#3 类似 `[Dialog(head="char_171_bldsk", delay=0)]台词`；
/// 2) IS#4~IS#6 散文段落纯文本。
List<Map<String, dynamic>> parseRoguelikeTextScript(
  String rawText, {
  required CharacterCatalog catalog,
}) {
  final cleaned = rawText
      .replaceFirst(RegExp(r'^\uFEFF'), '')
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n');
  final lines = <Map<String, dynamic>>[];
  final dialogPattern = RegExp(
    r'^\[Dialog\(([^)]*)\)\]\s*(.*)$',
    caseSensitive: false,
  );
  final headPattern = RegExp(r'head\s*=\s*"([^"]+)"');
  final divPattern = RegExp(r'^\[Div\]\s*(.*)$', caseSensitive: false);
  final headerTagPattern = RegExp(r'^\[(?:Title|Header)\b', caseSensitive: false);

  for (final rawLine in cleaned.split('\n')) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty) continue;
    if (headerTagPattern.hasMatch(trimmed)) continue;
    final divMatch = divPattern.firstMatch(trimmed);
    if (divMatch != null) {
      final divText = cleanLoreRichText(divMatch.group(1) ?? '');
      if (divText.isNotEmpty) {
        lines.add({'kind': 'section', 'text': divText});
      }
      continue;
    }
    final dialogMatch = dialogPattern.firstMatch(trimmed);
    if (dialogMatch != null) {
      final args = dialogMatch.group(1) ?? '';
      final text = cleanLoreRichText(dialogMatch.group(2) ?? '');
      if (text.isEmpty) continue;
      final head = headPattern.firstMatch(args)?.group(1)?.trim() ?? '';
      String? personId;
      String speaker = '';
      if (head.isNotEmpty) {
        personId = catalog.personIdForForm(head);
        if (personId != null) {
          speaker = catalog.people[personId]?.name ?? '';
        }
      }
      lines.add({
        'kind': 'dialogue',
        if (speaker.isNotEmpty) 'speaker': speaker,
        'personId': ?personId,
        'text': text,
      });
      continue;
    }
    if (trimmed.startsWith('[')) continue;
    final text = cleanLoreRichText(trimmed);
    if (text.isEmpty) continue;
    lines.add({'kind': 'narration', 'text': text});
  }
  return lines;
}

Future<LoreExtraBuildResult> buildLoreExtra({
  required CharacterCatalog catalog,
  required Map<String, dynamic> roguelikeTable,
  required Future<List<int>?> Function(String storyPath) loadStoryOptional,
  ArtworkVerifier? verifier,
  int concurrency = 8,
  void Function(int done, int total)? onIconProgress,
}) async {
  final topicsRaw = object(roguelikeTable['topics'], 'roguelike topics');
  final detailsRaw = object(roguelikeTable['details'], 'roguelike details');

  final topicIds = topicsRaw.keys.toList()..sort();
  final topicSummaries = <Map<String, dynamic>>[];
  final topicFiles = <String, Map<String, dynamic>>{};
  final allRelicIconUrls = <String>{};

  // 收集需要拉取的肉鸽脚本路径（月度小队谈话 + 结局图鉴），统一去重并行拉取。
  final storyPathsToLoad = <String>{};
  for (final topicId in topicIds) {
    final det = detailsRaw[topicId];
    if (det is! Map<String, dynamic>) continue;
    final archiveComp = det['archiveComp'];
    if (archiveComp is! Map<String, dynamic>) continue;
    final chats = (archiveComp['chat'] as Map?)?['chat'];
    if (chats is Map) {
      for (final chat in chats.values) {
        if (chat is! Map) continue;
        for (final item in (chat['chatItemList'] as List? ?? const [])) {
          if (item is! Map) continue;
          final rawPath = (item['chatStoryId'] as String? ?? '').trim();
          if (rawPath.isNotEmpty) storyPathsToLoad.add(rawPath.toLowerCase());
        }
      }
    }
    final endbooks = (archiveComp['endbook'] as Map?)?['endbook'];
    if (endbooks is Map) {
      for (final eb in endbooks.values) {
        if (eb is! Map) continue;
        for (final item
            in (eb['clientEndbookItemDatas'] as List? ?? const [])) {
          if (item is! Map) continue;
          final rawPath = (item['textId'] as String? ?? '').trim();
          if (rawPath.isNotEmpty) storyPathsToLoad.add(rawPath.toLowerCase());
        }
      }
    }
  }

  final loadedStories = <String, String>{};
  final missingStories = <String>[];
  final emptyParsedStories = <String>[];
  final storyPathList = storyPathsToLoad.toList()..sort();
  var nextIdx = 0;
  await Future.wait([
    for (var w = 0; w < concurrency; w++)
      () async {
        while (nextIdx < storyPathList.length) {
          final path = storyPathList[nextIdx++];
          final bytes = await loadStoryOptional(path);
          if (bytes != null && bytes.isNotEmpty) {
            final decoded = utf8.decode(bytes, allowMalformed: true);
            loadedStories[path] = decoded;
            if (parseRoguelikeTextScript(decoded, catalog: catalog).isEmpty) {
              emptyParsedStories.add(path);
            }
          } else {
            missingStories.add(path);
          }
        }
      }(),
  ]);
  missingStories.sort();
  emptyParsedStories.sort();

  var totalRelics = 0;
  var totalSquads = 0;
  var totalEndings = 0;

  for (final topicId in topicIds) {
    final topic = object(topicsRaw[topicId], 'topic $topicId');
    final det = detailsRaw[topicId];
    if (det is! Map<String, dynamic>) continue;
    final topicName = (topic['name'] as String? ?? topicId).trim();
    final lineText = cleanLoreRichText(topic['lineText'] as String? ?? '');
    final archiveComp =
        det['archiveComp'] as Map<String, dynamic>? ?? const {};
    final itemsMap = det['items'] as Map<String, dynamic>? ?? const {};

    // 1. 收藏品
    final relics = <Map<String, dynamic>>[];
    final rawRelics = (archiveComp['relic'] as Map?)?['relic'];
    if (rawRelics is Map) {
      final entries = rawRelics.entries.toList()
        ..sort((a, b) {
          final sa = ((a.value as Map)['relicSortId'] as num?)?.toInt() ?? 9999;
          final sb = ((b.value as Map)['relicSortId'] as num?)?.toInt() ?? 9999;
          if (sa != sb) return sa.compareTo(sb);
          return a.key.toString().compareTo(b.key.toString());
        });
      for (final entry in entries) {
        final relicMeta = entry.value as Map;
        final relicId = relicMeta['relicId'] as String? ?? entry.key.toString();
        final item = itemsMap[relicId];
        if (item is! Map<String, dynamic>) continue;
        final name = (item['name'] as String? ?? '').trim();
        if (name.isEmpty) continue;
        final desc = cleanLoreRichText(item['description'] as String? ?? '');
        final usage = cleanLoreRichText(item['usage'] as String? ?? '');
        if (desc.isEmpty && usage.isEmpty) continue;
        final iconId = (item['iconId'] as String? ?? relicId).trim();
        final iconUrl = iconId.isNotEmpty
            ? Uri(
                scheme: 'https',
                host: 'torappu.prts.wiki',
                pathSegments: [
                  'assets',
                  'roguelike_topic_itempic',
                  '$iconId.png',
                ],
              ).toString()
            : '';
        if (iconUrl.isNotEmpty) allRelicIconUrls.add(iconUrl);
        relics.add({
          'id': relicId,
          'orderId': (relicMeta['orderId'] as String? ?? '').trim(),
          'name': name,
          if (desc.isNotEmpty) 'description': desc,
          if (usage.isNotEmpty) 'usage': usage,
          if ((item['obtainApproach'] as String? ?? '').trim().isNotEmpty)
            'obtain': (item['obtainApproach'] as String).trim(),
          if ((item['rarity'] as String? ?? '').trim().isNotEmpty)
            'rarity': (item['rarity'] as String).trim(),
          if (iconId.isNotEmpty) 'iconId': iconId,
          if (iconUrl.isNotEmpty) 'iconUrl': iconUrl,
          'verified': false,
        });
      }
    }

    // 2. 月度小队与谈话
    final squads = <Map<String, dynamic>>[];
    final monthSquadRaw = det['monthSquad'] as Map<String, dynamic>? ?? const {};
    final chatsMap = (archiveComp['chat'] as Map?)?['chat'] as Map? ?? const {};
    final squadEntries = monthSquadRaw.entries.toList()
      ..sort((a, b) {
        final ma = a.value as Map;
        final mb = b.value as Map;
        final ya = '${ma['teamYear'] ?? ''}-${ma['teamMonth'] ?? ''}';
        final yb = '${mb['teamYear'] ?? ''}-${mb['teamMonth'] ?? ''}';
        final cmp = ya.compareTo(yb);
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });
    for (final entry in squadEntries) {
      final sq = entry.value;
      if (sq is! Map<String, dynamic>) continue;
      final squadId = sq['id'] as String? ?? entry.key;
      final teamName = (sq['teamName'] as String? ?? '').trim();
      if (teamName.isEmpty) continue;
      final teamDes = cleanLoreRichText(sq['teamDes'] as String? ?? '');
      final members = <Map<String, dynamic>>[];
      for (final rawMember in (sq['teamChars'] as List? ?? const [])) {
        if (rawMember is! Map) continue;
        final charId = rawMember['teamCharId'] as String? ?? '';
        final tmplId = rawMember['teamTmplId'] as String?;
        final formId =
            (tmplId != null && tmplId.isNotEmpty) ? tmplId : charId;
        final personId =
            catalog.personIdForForm(formId) ?? catalog.personIdForForm(charId);
        final personName = personId != null
            ? (catalog.people[personId]?.name ?? charId)
            : charId;
        if (charId.isNotEmpty) {
          members.add({
            'charId': charId,
            'personId': ?personId,
            'name': personName,
          });
        }
      }
      final chatId = sq['chatId'] as String? ?? '';
      final chatObj = chatsMap[chatId];
      final chats = <Map<String, dynamic>>[];
      if (chatObj is Map) {
        for (final item in (chatObj['chatItemList'] as List? ?? const [])) {
          if (item is! Map) continue;
          final storyId = (item['chatStoryId'] as String? ?? '').trim();
          final storyKey = storyId.toLowerCase();
          final rawText = loadedStories[storyKey];
          final parsedLines = rawText == null
              ? const <Map<String, dynamic>>[]
              : parseRoguelikeTextScript(rawText, catalog: catalog);
          final chatDesc = cleanLoreRichText(item['chatDesc'] as String? ?? '');
          chats.add({
            'floor': (item['floor'] as num?)?.toInt() ?? 0,
            if (chatDesc.isNotEmpty) 'desc': chatDesc,
            if (storyId.isNotEmpty) 'storyId': storyKey,
            if (parsedLines.isNotEmpty) 'lines': parsedLines,
          });
        }
      }
      squads.add({
        'id': squadId,
        'name': teamName,
        if ((sq['teamSubName'] as String? ?? '').trim().isNotEmpty)
          'subName': (sq['teamSubName'] as String).trim(),
        if ((sq['teamYear'] as String? ?? '').trim().isNotEmpty)
          'year': (sq['teamYear'] as String).trim(),
        if ((sq['teamMonth'] as String? ?? '').trim().isNotEmpty)
          'month': (sq['teamMonth'] as String).trim(),
        if (teamDes.isNotEmpty) 'description': teamDes,
        if (members.isNotEmpty) 'members': members,
        if (chats.isNotEmpty) 'chats': chats,
      });
    }

    // 3. 结局记录与结局图鉴
    final endings = <Map<String, dynamic>>[];
    final rawEndings = det['endings'] as Map<String, dynamic>? ?? const {};
    final rawEndbooks =
        (archiveComp['endbook'] as Map?)?['endbook'] as Map? ?? const {};
    final endbookByEndingId = <String, Map<String, dynamic>>{};
    for (final value in rawEndbooks.values) {
      if (value is Map<String, dynamic>) {
        final eid = value['endingId'] as String? ?? '';
        if (eid.isNotEmpty) endbookByEndingId[eid] = value;
      }
    }
    final endingEntries = rawEndings.entries.toList()
      ..sort((a, b) {
        final pa = ((a.value as Map)['priority'] as num?)?.toInt() ?? 999;
        final pb = ((b.value as Map)['priority'] as num?)?.toInt() ?? 999;
        if (pa != pb) return pa.compareTo(pb);
        return a.key.compareTo(b.key);
      });
    for (final entry in endingEntries) {
      final ending = entry.value;
      if (ending is! Map<String, dynamic>) continue;
      final endingId = ending['id'] as String? ?? entry.key;
      final name = (ending['name'] as String? ?? '').trim();
      if (name.isEmpty) continue;
      final desc = cleanLoreRichText(ending['desc'] as String? ?? '');
      final changeDesc = cleanLoreRichText(
        ending['changeEndingDesc'] as String? ?? '',
      );
      final eb = endbookByEndingId[endingId];
      final avgId = (eb?['avgId'] as String? ?? '').trim().toLowerCase();
      final ebEntries = <Map<String, dynamic>>[];
      if (eb != null) {
        final items = (eb['clientEndbookItemDatas'] as List? ?? const [])
            .whereType<Map>()
            .toList()
          ..sort(
            (a, b) => ((a['sortId'] as num?)?.toInt() ?? 0).compareTo(
              (b['sortId'] as num?)?.toInt() ?? 0,
            ),
          );
        for (final item in items) {
          final ebName = (item['endbookName'] as String? ?? '').trim();
          final textId = (item['textId'] as String? ?? '').trim().toLowerCase();
          final rawText = loadedStories[textId];
          final parsed = rawText == null
              ? const <Map<String, dynamic>>[]
              : parseRoguelikeTextScript(rawText, catalog: catalog);
          final body = parsed.map((l) => l['text'] as String).join('\n\n');
          if (ebName.isEmpty && body.isEmpty) continue;
          ebEntries.add({
            'id': item['endBookId'] as String? ?? textId,
            'title': ebName,
            if (body.isNotEmpty) 'text': body,
          });
        }
      }
      endings.add({
        'id': endingId,
        'name': name,
        if (desc.isNotEmpty) 'description': desc,
        if (changeDesc.isNotEmpty) 'changeDesc': changeDesc,
        if (avgId.isNotEmpty) 'avgId': avgId,
        if (ebEntries.isNotEmpty) 'entries': ebEntries,
      });
    }

    totalRelics += relics.length;
    totalSquads += squads.length;
    totalEndings += endings.length;

    topicSummaries.add({
      'id': topicId,
      'name': topicName,
      if (lineText.isNotEmpty) 'lineText': lineText,
      'relicCount': relics.length,
      'squadCount': squads.length,
      'endingCount': endings.length,
      'file': '$topicId.json.gz',
    });
    topicFiles[topicId] = {
      'id': topicId,
      'name': topicName,
      if (lineText.isNotEmpty) 'lineText': lineText,
      'relics': relics,
      'squads': squads,
      'endings': endings,
    };
  }

  // 校验藏品图标（当启用 --verify-art 时复用 ArtworkVerifier 与同一缓存）。
  var verifiedIcons = 0;
  if (verifier != null && allRelicIconUrls.isNotEmpty) {
    final results = await verifier.verifyUrls(
      allRelicIconUrls,
      concurrency: concurrency,
      onProgress: onIconProgress,
    );
    for (final file in topicFiles.values) {
      for (final relic in (file['relics'] as List).cast<Map<String, dynamic>>()) {
        final url = relic['iconUrl'] as String? ?? '';
        final ok = url.isNotEmpty && results[url] == true;
        relic['verified'] = ok;
        if (ok) verifiedIcons++;
      }
    }
  }

  // 构建覆盖模组 / 语音 / 时装 / 集成战略的统一倒排索引。
  final docs = <LoreExtraDoc>[];
  final includedIds = catalog.includedPeople.map((p) => p['id'] as String).toSet();
  final sortedPeople = catalog.people.values
      .where((p) => includedIds.contains(p.id))
      .toList()
    ..sort((a, b) => a.id.compareTo(b.id));

  var indexedModules = 0;
  var indexedVoices = 0;
  var indexedSkins = 0;
  var indexedRoguelike = 0;

  for (final person in sortedPeople) {
    final formNames = <String, String>{
      for (final form in person.forms)
        if ((form['id'] as String? ?? '').isNotEmpty)
          form['id'] as String: (form['label'] as String? ?? '').trim(),
    };
    String resolveFormName(String formId) {
      final label = formNames[formId] ?? '';
      return label.isNotEmpty && label != person.name ? label : '';
    }

    for (final module in person.modules) {
      final formId = module['formId'] as String? ?? '';
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.module,
          personId: person.id,
          personName: person.name,
          formId: formId,
          formName: resolveFormName(formId),
          subType: module['type'] as String? ?? '',
          entryId: module['id'] as String? ?? '',
          title: module['name'] as String? ?? '',
          subtitle: module['code'] as String? ?? '',
          text: module['desc'] as String? ?? '',
        ),
      );
      indexedModules++;
    }
    for (final voice in person.voices) {
      final formId = voice['formId'] as String? ?? '';
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.voice,
          personId: person.id,
          personName: person.name,
          formId: formId,
          formName: resolveFormName(formId),
          subType: voice['category'] as String? ?? '',
          entryId: voice['id'] as String? ?? '',
          title: voice['title'] as String? ?? '',
          text: voice['text'] as String? ?? '',
        ),
      );
      indexedVoices++;
    }
    for (final art in person.artCandidates) {
      if (art['kind'] != 'skin') continue;
      final text = [
        art['dialog'] as String? ?? '',
        art['description'] as String? ?? '',
        art['usage'] as String? ?? '',
      ].where((s) => s.isNotEmpty).join('\n');
      if (text.isEmpty) continue;
      final formId = art['formId'] as String? ?? '';
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.skin,
          personId: person.id,
          personName: person.name,
          formId: formId,
          formName: resolveFormName(formId),
          subType: 'skin',
          entryId: art['skinId'] as String? ?? art['title'] as String? ?? '',
          title: art['title'] as String? ?? '',
          subtitle: art['brand'] as String? ?? '',
          text: text,
        ),
      );
      indexedSkins++;
    }
  }

  for (final topicId in topicIds) {
    final topicData = topicFiles[topicId];
    if (topicData == null) continue;
    final topicName = topicData['name'] as String;
    for (final relic
        in (topicData['relics'] as List).cast<Map<String, dynamic>>()) {
      final text = [
        relic['description'] as String? ?? '',
        relic['usage'] as String? ?? '',
      ].where((s) => s.isNotEmpty).join('\n');
      if (text.isEmpty) continue;
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.roguelike,
          topicId: topicId,
          topicName: topicName,
          subType: 'relic',
          entryId: relic['id'] as String,
          title: relic['name'] as String,
          subtitle: relic['orderId'] as String? ?? '',
          text: text,
        ),
      );
      indexedRoguelike++;
    }
    for (final squad
        in (topicData['squads'] as List).cast<Map<String, dynamic>>()) {
      final parts = <String>[
        if ((squad['description'] as String? ?? '').isNotEmpty)
          squad['description'] as String,
      ];
      for (final chat
          in (squad['chats'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        if ((chat['desc'] as String? ?? '').isNotEmpty) {
          parts.add(chat['desc'] as String);
        }
        for (final line
            in (chat['lines'] as List? ?? const [])
                .cast<Map<String, dynamic>>()) {
          final speaker = line['speaker'] as String? ?? '';
          final lineText = line['text'] as String? ?? '';
          if (lineText.isEmpty) continue;
          parts.add(speaker.isEmpty ? lineText : '$speaker：$lineText');
        }
      }
      final text = parts.join('\n');
      if (text.isEmpty) continue;
      final members =
          (squad['members'] as List? ?? const []).cast<Map<String, dynamic>>();
      final memberPersonIds = <String>[];
      final seenMemberPids = <String>{};
      for (final m in members) {
        final pid = m['personId'] as String? ?? '';
        if (pid.isNotEmpty && seenMemberPids.add(pid)) {
          memberPersonIds.add(pid);
        }
      }
      final firstPid = memberPersonIds.firstOrNull ?? '';
      final memberNames = members
          .map((m) => m['name'] as String? ?? '')
          .where((n) => n.isNotEmpty)
          .join(' / ');
      final dateLabel = [
        squad['year'] as String? ?? '',
        squad['month'] as String? ?? '',
      ].where((s) => s.isNotEmpty).join('-');
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.roguelike,
          personId: firstPid,
          personName: memberNames,
          personIds: memberPersonIds,
          topicId: topicId,
          topicName: topicName,
          subType: 'squad',
          entryId: squad['id'] as String,
          title: squad['name'] as String,
          subtitle: dateLabel,
          text: text,
        ),
      );
      indexedRoguelike++;
    }
    for (final ending
        in (topicData['endings'] as List).cast<Map<String, dynamic>>()) {
      final parts = <String>[
        if ((ending['description'] as String? ?? '').isNotEmpty)
          ending['description'] as String,
        if ((ending['changeDesc'] as String? ?? '').isNotEmpty)
          ending['changeDesc'] as String,
        for (final entry
            in (ending['entries'] as List? ?? const [])
                .cast<Map<String, dynamic>>())
          if ((entry['text'] as String? ?? '').isNotEmpty)
            '${entry['title'] ?? ''}\n${entry['text']}'.trim(),
      ];
      final text = parts.join('\n');
      if (text.isEmpty) continue;
      docs.add(
        LoreExtraDoc(
          docId: docs.length,
          source: LoreExtraSourceType.roguelike,
          topicId: topicId,
          topicName: topicName,
          subType: 'ending',
          entryId: ending['id'] as String,
          title: ending['name'] as String,
          text: text,
        ),
      );
      indexedRoguelike++;
    }
  }

  final searchIndex = LoreExtraSearchIndex.build(docs);
  final searchIndexBytes = searchIndex.encodeCompressed();

  return LoreExtraBuildResult(
    roguelikeIndex: {
      'schema': 1,
      'topics': topicSummaries,
    },
    roguelikeTopicFiles: topicFiles,
    searchIndexBytes: searchIndexBytes,
    statistics: {
      'roguelikeTopics': topicSummaries.length,
      'roguelikeRelics': totalRelics,
      'roguelikeSquads': totalSquads,
      'roguelikeEndings': totalEndings,
      'roguelikeScriptsLoaded': loadedStories.length,
      'roguelikeScriptsRequested': storyPathList.length,
      'roguelikeMissingScriptCount': missingStories.length,
      if (missingStories.isNotEmpty) 'roguelikeMissingScripts': missingStories,
      'roguelikeEmptyScriptCount': emptyParsedStories.length,
      if (emptyParsedStories.isNotEmpty)
        'roguelikeEmptyScripts': emptyParsedStories,
      'roguelikeVerifiedIcons': verifiedIcons,
      'indexedDocs': docs.length,
      'indexedModules': indexedModules,
      'indexedVoices': indexedVoices,
      'indexedSkins': indexedSkins,
      'indexedRoguelike': indexedRoguelike,
      'searchIndexBytes': searchIndexBytes.length,
    },
  );
}

/// 将扩展档案数据写入目标目录并生成内容哈希 `manifest.json`。
Future<String> writeLoreExtraFiles(
  Directory loreExtraDir,
  LoreExtraBuildResult data, {
  required String generatedAt,
}) async {
  final roguelikeDir = await Directory(
    '${loreExtraDir.path}/roguelike',
  ).create(recursive: true);
  final hashes = <String, String>{};

  final rlIndexBytes = utf8.encode(jsonEncode(data.roguelikeIndex));
  await File('${roguelikeDir.path}/index.json').writeAsBytes(rlIndexBytes);
  hashes['roguelike/index.json'] = sha256.convert(rlIndexBytes).toString();

  final sortedTopics = data.roguelikeTopicFiles.keys.toList()..sort();
  for (final topicId in sortedTopics) {
    final gzBytes = gzip.encode(
      utf8.encode(jsonEncode(data.roguelikeTopicFiles[topicId])),
    );
    await File('${roguelikeDir.path}/$topicId.json.gz').writeAsBytes(gzBytes);
    hashes['roguelike/$topicId.json.gz'] = sha256.convert(gzBytes).toString();
  }

  await File(
    '${loreExtraDir.path}/search_index.bin.gz',
  ).writeAsBytes(data.searchIndexBytes);
  hashes['search_index.bin.gz'] =
      sha256.convert(data.searchIndexBytes).toString();

  final version = sha256
      .convert(utf8.encode(jsonEncode(hashes)))
      .toString()
      .substring(0, 16);

  await File('${loreExtraDir.path}/manifest.json').writeAsString(
    jsonEncode({
      'schema': 1,
      'version': version,
      'generatedAt': generatedAt,
      'files': hashes,
      'attribution': 'PRTS Wiki / ArknightsGameResource',
    }),
  );
  return version;
}

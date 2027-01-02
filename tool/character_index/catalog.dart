import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/story_player/script.dart';

const professions = <String, String>{
  'PIONEER': '先锋',
  'WARRIOR': '近卫',
  'TANK': '重装',
  'SNIPER': '狙击',
  'CASTER': '术师',
  'MEDIC': '医疗',
  'SUPPORT': '辅助',
  'SPECIAL': '特种',
};

Map<String, dynamic> object(Object? value, String context) {
  if (value is! Map<String, dynamic>) {
    throw FormatException('$context 必须是 JSON 对象');
  }
  return value;
}

List<dynamic> array(Object? value, String context) {
  if (value is! List) throw FormatException('$context 必须是 JSON 数组');
  return value;
}

String normalizedName(String value) =>
    value.trim().replaceAll('（', '(').replaceAll('）', ')');

String detailFilename(String id) => characterDetailFilename(id);

/// NPC 人物 ID 与 PRTS 剧情角色一览页的 slug 规则保持一致。
String npcId(String name) {
  final slug = Uri.encodeComponent(name).replaceAllMapped(
    RegExp(r"[!'()*~]"),
    (match) => '%${match[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
  );
  return 'npc:$slug';
}

Uri mediaUri(String filename, {int? width}) {
  final hash = md5.convert(utf8.encode(filename)).toString();
  final segments = [
    if (width != null) 'thumb',
    hash[0],
    hash.substring(0, 2),
    filename,
    if (width != null) '${width}px-$filename',
  ];
  return Uri(scheme: 'https', host: 'media.prts.wiki', pathSegments: segments);
}

class ArchivePerson {
  ArchivePerson({
    required this.id,
    required this.kind,
    required this.name,
    this.appellation = '',
    this.faction = '',
  });

  final String id;
  final String kind;
  final String name;
  final String appellation;
  final String faction;
  final Set<String> aliases = {};
  final List<Map<String, dynamic>> forms = [];
  final List<Map<String, dynamic>> profile = [];
  final List<Map<String, dynamic>> artCandidates = [];
  final List<Map<String, dynamic>> appearances = [];
  final List<Map<String, dynamic>> modules = [];
  final Map<String, List<Map<String, dynamic>>> voiceLangs = {};
  final List<Map<String, dynamic>> voices = [];

  int get lineCount => appearances.fold(
    0,
    (sum, appearance) => sum + (appearance['lineCount'] as int),
  );

  /// 卡片默认图严格按形态顺序取标准立绘，
  /// 不让 artCandidates 的插入顺序（character_table 键序）影响默认展示。
  Map<String, dynamic>? get portrait {
    for (final form in forms) {
      final base = artCandidates
          .where(
            (art) =>
                art['formId'] == form['id'] &&
                art['kind'] == 'elite0' &&
                art['verified'] == true,
          )
          .firstOrNull;
      if (base != null) return base;
    }
    // 形态顺序全无图时退回任一已验证立绘，有图仍好过文字占位。
    return artCandidates
        .where(
          (art) =>
              art['verified'] == true &&
              (art['kind'] == 'elite0' || art['kind'] == 'avg'),
        )
        .firstOrNull;
  }

  Map<String, dynamic> toIndex() => {
    'id': id,
    'kind': kind,
    'name': name,
    'appellation': appellation,
    'aliases': aliases.toList()..sort(),
    'faction': faction,
    'portraitUrl': portrait?['url'],
    'thumbnailUrl': portrait?['thumbnailUrl'],
    if (forms.isNotEmpty) 'class': forms.first['class'],
    if (forms.isNotEmpty) 'rarity': forms.first['rarity'],
    'forms': forms,
    'firstStory': appearances.firstOrNull?['story'],
    'storyCount': appearances.length,
    'lineCount': lineCount,
    'searchText': {
      name,
      appellation,
      ...aliases,
      faction,
      ...forms.map((form) => form['class'] as String),
    }.join(' ').toLowerCase(),
    'detailFile': detailFilename(id),
  };

  Map<String, dynamic> toDetail() => {
    'id': id,
    'profile': profile,
    'artCandidates': artCandidates,
    'appearances': appearances,
    if (modules.isNotEmpty) 'modules': modules,
    if (voiceLangs.isNotEmpty) 'voiceLangs': voiceLangs,
    if (voices.isNotEmpty) 'voices': voices,
  };
}

/// 构建期复用播放器解析器；不依赖 Flutter 或运行时缓存。
class CharacterCatalog {
  final Map<String, ArchivePerson> people = {};
  final Map<String, String> _speakerIds = {};
  final Map<String, String> _formToPerson = {};
  final Map<String, Map<String, dynamic>> stories = {};
  final Map<String, Map<String, dynamic>> unmatched = {};
  // 全部 avg 资源使用统计：key -> {故事篇目 Set、共现说话人计数 Map}。
  // 覆盖已归属与未归属说话人，供构建后生成人工对照表。
  final Map<String, Map<String, dynamic>> avgKeyUsage = {};
  final Map<String, int> speakerLines = {};
  final List<Map<String, dynamic>> excludedNpcs = [];
  final List<Map<String, dynamic>> mergeCandidates = [];
  final List<String> npcOperatorOverlaps = [];
  final Set<String> blocklist = {};
  final Set<String> _processedStories = {};
  int namedLines = 0;
  int matchedLines = 0;
  int blockedLines = 0;
  int formMergeCount = 0;
  int patchFormCount = 0;
  int duplicateStoryEntries = 0;

  void _register(String alias, String id) {
    alias = normalizedName(alias);
    if (alias.isEmpty) throw const FormatException('别名不得为空');
    final previous = _speakerIds[alias];
    if (previous != null && previous != id) {
      throw FormatException('人物称呼冲突：$alias 同时指向 $previous 和 $id');
    }
    _speakerIds[alias] = id;
    if (alias != people[id]!.name) people[id]!.aliases.add(alias);
  }

  void loadOperators({
    required Map<String, dynamic> characters,
    required Map<String, dynamic> patches,
    required Map<String, dynamic> handbook,
    required List<dynamic> merges,
    Map<String, dynamic> teams = const {},
  }) {
    final units = <String, Map<String, dynamic>>{};
    for (final entry in characters.entries) {
      final unit = object(entry.value, entry.key);
      if (unit['isNotObtainable'] == false &&
          professions.containsKey(unit['profession'])) {
        units[entry.key] = unit;
      }
    }
    if (units.isEmpty) throw const FormatException('未找到可获取干员');
    final parents = <String, String>{};
    final patchUnits = object(patches['patchChars'], 'patchChars');
    for (final entry in object(patches['infos'], 'patch infos').entries) {
      if (!units.containsKey(entry.key)) {
        throw FormatException('形态所属干员不存在：${entry.key}');
      }
      final info = object(entry.value, 'patch info ${entry.key}');
      for (final id in array(info['tmplIds'], 'tmplIds').cast<String>()) {
        if (id == entry.key) continue;
        if (units.containsKey(id) || parents.containsKey(id)) {
          throw FormatException('重复的 patch 形态：$id');
        }
        units[id] = object(patchUnits[id], 'patch $id');
        parents[id] = entry.key;
        patchFormCount++;
      }
    }
    for (final value in merges) {
      final merge = object(value, 'form_merge');
      final base = merge['base'];
      final alt = merge['alt'];
      if (base is! String ||
          alt is! String ||
          base == alt ||
          !units.containsKey(base) ||
          !units.containsKey(alt) ||
          parents.containsKey(alt)) {
        throw FormatException('无效或重复的异格合并：$base ← $alt');
      }
      // 只接受一层明确归属，拒绝循环和依赖表顺序的链式合并。
      if (parents.containsKey(base) || parents.containsValue(alt)) {
        throw FormatException('异格合并不得成链或成环：$base ← $alt');
      }
      parents[alt] = base;
      formMergeCount++;
    }
    final profiles = object(handbook['handbookDict'], 'handbookDict');
    for (final entry in units.entries) {
      if (parents.containsKey(entry.key)) continue;
      final unit = entry.value;
      final name = normalizedName(unit['name'] as String);
      final id = 'op:${entry.key}';
      people[id] = ArchivePerson(
        id: id,
        kind: 'operator',
        name: name,
        appellation: unit['appellation'] as String? ?? '',
        faction: _factionName(unit, teams),
      );
    }
    for (final entry in units.entries) {
      final base = parents[entry.key] ?? entry.key;
      final person = people['op:$base']!;
      final unit = entry.value;
      final profession = professions[unit['profession']];
      final rarity = int.tryParse(
        '${unit['rarity']}'.replaceFirst('TIER_', ''),
      );
      if (profession == null || rarity == null || rarity < 1 || rarity > 6) {
        throw FormatException('干员职业或星级无效：${entry.key}');
      }
      final isPatch = patchUnits.containsKey(entry.key);
      final name = normalizedName(unit['name'] as String);
      final displayName = isPatch ? '$name($profession)' : name;
      person.forms.add({
        'id': entry.key,
        'label': displayName,
        'class': profession,
        'rarity': rarity,
      });
      _formToPerson[entry.key] = person.id;
      _register(name, person.id);
      _register(displayName, person.id);
      // 英文名只用于搜索，不据此推断剧情说话人身份。
      final appellation = unit['appellation'] as String? ?? '';
      if (appellation.isNotEmpty && appellation != person.appellation) {
        person.aliases.add(appellation);
      }
      person.artCandidates.addAll([
        for (final (suffix, kind) in [
          ('', 'avatar'),
          ('_1', 'elite0'),
          ('_2', 'elite2'),
        ])
          {
            'formId': entry.key,
            'kind': kind,
            'url': mediaUri(
              '${kind == 'avatar' ? '头像' : '立绘'}_$displayName$suffix.png',
            ).toString(),
            'verified': false,
          },
      ]);
      final profile = profiles[entry.key];
      if (profile != null) {
        _loadProfile(
          person,
          entry.key,
          object(profile, 'handbook ${entry.key}'),
        );
      }
    }
    // 标准形态始终排首位，避免上游 JSON 的 key 顺序改变默认展示；
    // 立绘候选同步重排，保证卡片默认图与详情画廊顺序一致。
    for (final person in people.values) {
      final base = person.id.substring(3);
      final index = person.forms.indexWhere((form) => form['id'] == base);
      if (index > 0) {
        person.forms.insert(0, person.forms.removeAt(index));
        _orderArtCandidates(person);
      }
    }
    _findMergeCandidates(units, parents);
  }

  void _orderArtCandidates(ArchivePerson person) {
    final ordered = <Map<String, dynamic>>[];
    for (final form in person.forms) {
      ordered.addAll(
        person.artCandidates.where((art) => art['formId'] == form['id']),
      );
    }
    // 出现 forms 之外的 formId 属于上游异常，保持原序交由后续校验暴露。
    if (ordered.length != person.artCandidates.length) return;
    person.artCandidates
      ..clear()
      ..addAll(ordered);
  }

  /// 通过干员/升变形态 ID 查找对应人物 ID（如 `char_1001_amiya2` -> `op:char_002_amiya`）。
  String? personIdForForm(String formId) => _formToPerson[formId];

  /// 加载干员模组故事（`uniequip_table.json`）。专属模组优先，默认证章置后。
  int loadModules(Map<String, dynamic> source) {
    final equipDict = object(source['equipDict'], 'equipDict');
    final rawMissions = source['missionList'];
    final missionMap = rawMissions is Map<String, dynamic>
        ? rawMissions
        : const <String, dynamic>{};
    var count = 0;
    for (final entry in equipDict.entries) {
      final equip = object(entry.value, 'equip ${entry.key}');
      final charId = equip['charId'] as String? ?? '';
      final tmplId = equip['tmplId'] as String?;
      final formId = (tmplId != null && tmplId.isNotEmpty) ? tmplId : charId;
      final personId = _formToPerson[formId] ?? _formToPerson[charId];
      if (personId == null) continue;
      final person = people[personId]!;
      final resolvedFormId = person.forms.any((f) => f['id'] == formId)
          ? formId
          : charId;
      final desc = cleanLoreRichText(equip['uniEquipDesc'] as String? ?? '');
      if (desc.isEmpty) continue;
      final type = equip['type'] as String? ?? 'INITIAL';
      final typeName1 = (equip['typeName1'] as String? ?? '').trim();
      final typeName2 = (equip['typeName2'] as String? ?? '').trim();
      final code = typeName2.isNotEmpty
          ? '$typeName1-$typeName2'
          : (typeName1.isNotEmpty
                ? typeName1
                : (equip['typeIcon'] as String? ?? '').toUpperCase());
      final missionIds = (equip['missionList'] as List? ?? const [])
          .whereType<String>()
          .toList();
      final missions = <String>[
        for (final mid in missionIds)
          if (missionMap[mid] is Map &&
              ((missionMap[mid] as Map)['desc'] as String? ?? '')
                  .trim()
                  .isNotEmpty)
            cleanLoreRichText((missionMap[mid] as Map)['desc'] as String),
      ];
      final unlockParts = <String>[];
      final evolve = equip['unlockEvolvePhase'] as String? ?? '';
      final level = (equip['unlockLevel'] as num?)?.toInt() ?? 0;
      if (evolve == 'PHASE_2') {
        unlockParts.add(level > 0 ? '精英二 Lv.$level' : '精英二');
      } else if (evolve == 'PHASE_1') {
        unlockParts.add(level > 0 ? '精英一 Lv.$level' : '精英一');
      }
      final favor = (equip['unlockFavorPoint'] as num?)?.toInt() ?? 0;
      if (favor > 0) {
        final percent = favor >= 10000
            ? 100
            : (favor >= 25570 ? 200 : (favor / 100).round());
        if (percent > 0) unlockParts.add('信赖 $percent%');
      }
      person.modules.add({
        'id': equip['uniEquipId'] as String? ?? entry.key,
        'formId': resolvedFormId,
        'name': (equip['uniEquipName'] as String? ?? '').trim(),
        'type': type,
        'code': code,
        'desc': desc,
        if (unlockParts.isNotEmpty) 'unlock': unlockParts.join(' · '),
        if (missions.isNotEmpty) 'missions': missions,
      });
      count++;
    }
    for (final person in people.values) {
      if (person.modules.length <= 1) continue;
      final formOrder = <String, int>{
        for (var i = 0; i < person.forms.length; i++)
          person.forms[i]['id'] as String: i,
      };
      person.modules.sort((a, b) {
        final fa = formOrder[a['formId']] ?? 999;
        final fb = formOrder[b['formId']] ?? 999;
        if (fa != fb) return fa.compareTo(fb);
        final aInit = a['type'] == 'INITIAL' ? 1 : 0;
        final bInit = b['type'] == 'INITIAL' ? 1 : 0;
        if (aInit != bInit) return aInit.compareTo(bInit);
        return (a['id'] as String).compareTo(b['id'] as String);
      });
    }
    return count;
  }

  static const List<String> _voiceLangOrder = [
    'CN_MANDARIN',
    'CN_TOPOLECT',
    'JP',
    'EN',
    'KR',
    'LINKAGE',
  ];

  static String classifyVoiceCategory(String placeType, String title) {
    final place = placeType.toUpperCase();
    if (title.contains('信赖提升') ||
        title.contains('晋升') ||
        title.contains('干员报到') ||
        place == 'GATCHA' ||
        place == 'EVOLVE') {
      return 'trust';
    }
    if (place.startsWith('BUILDING_') ||
        title.contains('进驻设施') ||
        title.contains('戳一下') ||
        title.contains('信赖触摸')) {
      return 'base';
    }
    if (place.startsWith('BATTLE_') ||
        title.contains('编入队伍') ||
        title.contains('任命队长') ||
        title.contains('行动出发') ||
        title.contains('行动开始') ||
        title.contains('选中干员') ||
        title.contains('部署') ||
        title.contains('作战中') ||
        title.contains('结束行动') ||
        title.contains('完成高难') ||
        title.contains('行动失败')) {
      return 'battle';
    }
    return 'daily';
  }

  static String parseVoiceAudioDir(Object? rawVoicePath) {
    if (rawVoicePath is! String) return '';
    final segments = rawVoicePath
        .trim()
        .split(RegExp(r'[/\\]+'))
        .where((s) => s.isNotEmpty)
        .toList();
    if (segments.isEmpty) return '';
    final dir = segments.last.toLowerCase();
    return RegExp(r'^[a-z0-9_]+$').hasMatch(dir) ? dir : '';
  }

  /// 加载干员语音台词与多语种 CV（`charword_table.json`）。仅存单份中文台词文本。
  int loadVoices(Map<String, dynamic> source) {
    final charWords = object(source['charWords'], 'charWords');
    final voiceLangDict = object(source['voiceLangDict'], 'voiceLangDict');
    final rawTypeDict = source['voiceLangTypeDict'];
    final typeDict = rawTypeDict is Map<String, dynamic>
        ? rawTypeDict
        : const <String, dynamic>{};

    // 按 wordKey 分组台词。
    final wordsByKey = <String, List<Map<String, dynamic>>>{};
    for (final entry in charWords.entries) {
      final word = object(entry.value, 'charWord ${entry.key}');
      final wordKey = word['wordKey'] as String? ?? '';
      final voiceId = word['voiceId'] as String? ?? '';
      final text = cleanLoreRichText(word['voiceText'] as String? ?? '');
      if (wordKey.isEmpty || voiceId.isEmpty || text.isEmpty) continue;
      wordsByKey.putIfAbsent(wordKey, () => []).add(word);
    }

    var totalVoices = 0;
    for (final person in people.values) {
      if (person.kind != 'operator') continue;
      for (final form in person.forms) {
        final formId = form['id'] as String;
        final langEntry = voiceLangDict[formId];
        final langs = <Map<String, dynamic>>[];
        String primaryWordKey = formId;
        if (langEntry is Map<String, dynamic>) {
          final dict = langEntry['dict'];
          if (dict is Map<String, dynamic>) {
            for (final item in dict.entries) {
              final info = item.value;
              if (info is! Map<String, dynamic>) continue;
              final langCode = info['voiceLangType'] as String? ?? item.key;
              final wordKey = info['wordkey'] as String? ?? formId;
              final audioDir = parseVoiceAudioDir(info['voicePath']);
              final cvs = (info['cvName'] as List? ?? const [])
                  .whereType<String>()
                  .map((s) => s.trim())
                  .where((s) => s.isNotEmpty)
                  .toList();
              final typeInfo = typeDict[langCode];
              final label = typeInfo is Map
                  ? (typeInfo['name'] as String? ?? langCode)
                  : langCode;
              final group = typeInfo is Map
                  ? (typeInfo['groupType'] as String? ?? 'CUSTOM')
                  : 'CUSTOM';
              langs.add({
                'lang': langCode,
                'label': label,
                'group': group,
                'wordKey': wordKey,
                if (audioDir.isNotEmpty) 'audioDir': audioDir,
                'cv': cvs,
              });
            }
          }
        }
        langs.sort((a, b) {
          final ia = _voiceLangOrder.indexOf(a['lang'] as String);
          final ib = _voiceLangOrder.indexOf(b['lang'] as String);
          final ra = ia < 0 ? 99 : ia;
          final rb = ib < 0 ? 99 : ib;
          if (ra != rb) return ra.compareTo(rb);
          return (a['lang'] as String).compareTo(b['lang'] as String);
        });
        if (langs.isNotEmpty) {
          person.voiceLangs[formId] = langs;
          final cn = langs.where((l) => l['lang'] == 'CN_MANDARIN').firstOrNull;
          final preferred = cn ?? langs.first;
          final candidateKey = preferred['wordKey'] as String;
          if (wordsByKey.containsKey(candidateKey)) {
            primaryWordKey = candidateKey;
          }
        }
        final rawWords = wordsByKey[primaryWordKey] ?? wordsByKey[formId];
        if (rawWords == null || rawWords.isEmpty) continue;
        final sortedWords = List<Map<String, dynamic>>.of(rawWords)
          ..sort((a, b) {
            final ia = (a['voiceIndex'] as num?)?.toInt() ?? 9999;
            final ib = (b['voiceIndex'] as num?)?.toInt() ?? 9999;
            if (ia != ib) return ia.compareTo(ib);
            return (a['voiceId'] as String).compareTo(b['voiceId'] as String);
          });
        final seenVoiceIds = <String>{};
        for (final word in sortedWords) {
          final voiceId = word['voiceId'] as String;
          if (!seenVoiceIds.add(voiceId)) continue;
          final title = (word['voiceTitle'] as String? ?? '').trim();
          final text = cleanLoreRichText(word['voiceText'] as String? ?? '');
          if (text.isEmpty) continue;
          final placeType = word['placeType'] as String? ?? '';
          final lockDesc = cleanLoreRichText(
            word['lockDescription'] as String? ?? '',
          );
          person.voices.add({
            'id': voiceId,
            'formId': formId,
            'title': title.isEmpty ? voiceId : title,
            'text': text,
            'category': classifyVoiceCategory(placeType, title),
            if (lockDesc.isNotEmpty) 'unlock': lockDesc,
            'index': (word['voiceIndex'] as num?)?.toInt() ?? 0,
          });
          totalVoices++;
        }
      }
    }
    return totalVoices;
  }

  /// 加载干员时装立绘与故事文案（`skin_table.json`）。过滤默认/精二立绘，只保留 `@` 时装。
  int loadSkins(Map<String, dynamic> source) {
    final charSkins = object(source['charSkins'], 'charSkins');
    var count = 0;
    final perPersonSkins = <String, List<Map<String, dynamic>>>{};
    for (final entry in charSkins.entries) {
      final skin = object(entry.value, 'skin ${entry.key}');
      final skinId = skin['skinId'] as String? ?? entry.key;
      if (!skinId.contains('@')) continue;
      final charId = skin['charId'] as String? ?? '';
      final tmplId = skin['tmplId'] as String?;
      final formId = (tmplId != null && tmplId.isNotEmpty) ? tmplId : charId;
      final personId = _formToPerson[formId] ?? _formToPerson[charId];
      if (personId == null) continue;
      final person = people[personId]!;
      final resolvedFormId = person.forms.any((f) => f['id'] == formId)
          ? formId
          : charId;
      final display = skin['displaySkin'];
      if (display is! Map<String, dynamic>) continue;
      final skinName = (display['skinName'] as String? ?? '').trim();
      if (skinName.isEmpty) continue;
      final rawArtId =
          (skin['portraitId'] as String?) ??
          (skin['illustId'] as String?)?.replaceFirst(
            RegExp(r'^illust_'),
            '',
          ) ??
          '';
      final artId = rawArtId.trim();
      if (artId.isEmpty ||
          !RegExp(r'^[A-Za-z0-9_@#.\-]+$').hasMatch(artId)) {
        continue;
      }
      final url = Uri(
        scheme: 'https',
        host: 'torappu.prts.wiki',
        pathSegments: ['assets', 'char_arts', '$artId.png'],
      ).toString();
      final brand = (display['skinGroupName'] as String? ?? '').trim();
      final dialog = cleanLoreRichText(display['dialog'] as String? ?? '');
      final usage = cleanLoreRichText(display['usage'] as String? ?? '');
      final description = cleanLoreRichText(
        display['description'] as String? ?? '',
      );
      final drawerList = (display['drawerList'] as List? ?? const [])
          .whereType<String>()
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      final obtain = (display['obtainApproach'] as String? ?? '').trim();
      final sortId = (display['sortId'] as num?)?.toInt() ?? 0;
      perPersonSkins.putIfAbsent(personId, () => []).add({
        'formId': resolvedFormId,
        'kind': 'skin',
        'skinId': skinId,
        'title': skinName,
        if (brand.isNotEmpty) 'brand': brand,
        if (dialog.isNotEmpty) 'dialog': dialog,
        if (usage.isNotEmpty) 'usage': usage,
        if (description.isNotEmpty) 'description': description,
        if (drawerList.isNotEmpty) 'drawer': drawerList.join(' / '),
        if (obtain.isNotEmpty) 'obtain': obtain,
        'sortId': sortId,
        'url': url,
        'verified': false,
      });
      count++;
    }
    for (final entry in perPersonSkins.entries) {
      final person = people[entry.key]!;
      final skins = entry.value
        ..sort((a, b) {
          final sa = a['sortId'] as int;
          final sb = b['sortId'] as int;
          if (sa != sb) return sa.compareTo(sb);
          return (a['skinId'] as String).compareTo(b['skinId'] as String);
        });
      for (final skin in skins) {
        skin.remove('sortId');
        person.artCandidates.add(skin);
      }
      _orderArtCandidates(person);
    }
    return count;
  }

  String _factionName(Map<String, dynamic> unit, Map<String, dynamic> teams) {
    final id = unit['teamId'] ?? unit['groupId'] ?? unit['nationId'] ?? '';
    final entry = teams[id];
    return entry is Map
        ? entry['powerName'] as String? ?? id.toString()
        : id.toString();
  }

  void _loadProfile(
    ArchivePerson person,
    String formId,
    Map<String, dynamic> source,
  ) {
    for (final value in array(source['storyTextAudio'], 'storyTextAudio')) {
      final section = object(value, '档案章节');
      for (final value in array(section['stories'], 'stories')) {
        final story = object(value, '档案正文');
        final text = story['storyText'] as String? ?? '';
        if (text.trim().isEmpty) continue;
        person.profile.add({
          'formId': formId,
          'title': section['storyTitle'] as String? ?? '',
          'text': text,
          if (story['patchIdList'] != null) 'formIds': story['patchIdList'],
        });
      }
    }
  }

  void _findMergeCandidates(
    Map<String, Map<String, dynamic>> units,
    Map<String, String> parents,
  ) {
    final englishIds = <String, List<String>>{};
    for (final entry in units.entries) {
      final name = '${entry.value['appellation']}'.toLowerCase();
      englishIds.putIfAbsent(name, () => []).add(entry.key);
    }
    for (final entry in units.entries) {
      if (parents.containsKey(entry.key)) continue;
      final name = '${entry.value['appellation']}'.toLowerCase();
      final position = name.indexOf(' the ');
      if (position < 1) continue;
      final candidates = englishIds[name.substring(0, position)] ?? [];
      for (final base in candidates.where((id) => id != entry.key)) {
        mergeCandidates.add({
          'base': base,
          'alt': entry.key,
          'name': entry.value['name'],
          'reason': '英文名 the 模式，仅提示，不自动合并',
        });
      }
    }
  }

  Element? _tableOf(Element element) {
    for (var parent = element.parent; parent != null; parent = parent.parent) {
      if (parent.localName == 'table') return parent;
    }
    return null;
  }

  void loadNpcs(String source) {
    final document = html.parse(source);
    var rowsFound = 0;
    for (final table in document.querySelectorAll('table')) {
      if (!table
          .querySelectorAll('th')
          .any(
            (cell) => cell.text.trim() == '名称/代号' && _tableOf(cell) == table,
          )) {
        continue;
      }
      for (final row in table.querySelectorAll('tr')) {
        if (_tableOf(row) != table) continue;
        final cells = row.children
            .where((cell) => cell.localName == 'td')
            .toList();
        if (cells.length != 4) continue;
        final name = normalizedName(cells[0].text);
        if (name.isEmpty) continue;
        rowsFound++;
        if (blocklist.contains(name) ||
            RegExp(r'^[？?]+$|的(?:父母|父亲|母亲)$').hasMatch(name) ||
            name == '占位符') {
          excludedNpcs.add({'name': name, 'reason': '占位、群体或排除表'});
          continue;
        }
        if (_speakerIds[name]?.startsWith('op:') == true) {
          npcOperatorOverlaps.add(name);
          continue;
        }
        final id = npcId(name);
        final person = people.putIfAbsent(
          id,
          () => ArchivePerson(id: id, kind: 'npc', name: name),
        );
        _register(name, id);
        final text = cells[1].text.trim();
        if (text.isNotEmpty &&
            !person.profile.any((section) => section['text'] == text)) {
          person.profile.add({
            'title': '人物简介',
            'text': text,
            'source': cells[2].text.trim(),
          });
        }
        for (final image in cells[3].querySelectorAll('img[src]')) {
          final uri = Uri.tryParse(image.attributes['src']!);
          if (uri == null ||
              uri.scheme != 'https' ||
              uri.host != 'media.prts.wiki') {
            continue;
          }
          final segments = uri.pathSegments;
          final filename =
              segments.firstOrNull == 'thumb' && segments.length >= 4
              ? segments[3]
              : segments.lastOrNull ?? '';
          if (!filename.startsWith('Avg_') || !filename.endsWith('.png')) {
            continue;
          }
          final url = mediaUri(filename).toString();
          if (person.artCandidates.any((art) => art['url'] == url)) continue;
          person.artCandidates.add({
            'kind': 'avg',
            'url': url,
            'verified': false,
          });
        }
      }
    }
    if (rowsFound == 0) throw const FormatException('未找到剧情角色一览的四列人物表');
  }

  void loadAliases(Map<String, dynamic> aliases) {
    for (final entry in aliases.entries) {
      final id = entry.value;
      if (id is! String || !people.containsKey(id)) {
        throw FormatException('别名指向不存在的人物：${entry.key} → $id');
      }
      if (blocklist.contains(normalizedName(entry.key))) {
        throw FormatException('别名与排除表冲突：${entry.key}');
      }
      _register(entry.key, id);
    }
  }

  /// 人工收录表：边缘人物建卡与伪装/归属合并。
  /// [groupPatterns] 为群体/职务称呼正则，建卡名单命中即拒绝，防群体误建卡。
  void loadNpcExtras(
    Map<String, dynamic> extras, {
    Set<String> groupPatterns = const {},
  }) {
    final groups = Set<String>.of(groupPatterns);
    for (final entry in extras.entries) {
      final name = normalizedName(entry.key);
      final spec = object(entry.value, 'npc_extra ${entry.key}');
      if (name.isEmpty) throw const FormatException('npc_extra 名不得为空');
      if (blocklist.contains(name)) {
        throw FormatException('npc_extra 名与排除表冲突：$name');
      }
      final mergeInto = spec['mergeInto'] as String?;
      if (mergeInto != null) {
        if (!people.containsKey(mergeInto)) {
          throw FormatException('npc_extra 归并目标不存在：$name → $mergeInto');
        }
        final previous = _speakerIds[name];
        if (previous != null && previous != mergeInto) {
          throw FormatException('人物称呼冲突：$name 已指向 $previous');
        }
        _register(name, mergeInto);
        final aliases = spec['aliases'];
        if (aliases != null) {
          for (final alias in array(
            aliases,
            'npc_extra aliases',
          ).cast<String>()) {
            _register(alias, mergeInto);
          }
        }
        continue;
      }
      for (final pattern in groups) {
        final regex = RegExp(pattern);
        if (regex.hasMatch(name)) {
          throw FormatException('npc_extra 建卡名属于群体称呼：$name（规则：$pattern）');
        }
      }
      final faction = spec['faction'] as String?;
      if (faction != null && faction.isEmpty) {
        throw const FormatException('npc_extra faction 不得为空串');
      }
      final id = npcId(name);
      final person = people.putIfAbsent(
        id,
        () => ArchivePerson(
          id: id,
          kind: 'npc',
          name: name,
          faction: faction ?? '',
        ),
      );
      if (faction != null && faction.isNotEmpty && person.faction.isEmpty) {
        throw FormatException('npc_extra faction 与已有人物不一致：$name');
      }
      _register(name, id);
      final avg = spec['avg'] as String?;
      if (avg != null && avg.isNotEmpty) {
        if (!RegExp(r'^[A-Za-z0-9_$#]+$').hasMatch(avg)) {
          throw FormatException('npc_extra avg 资源名不安全：$avg');
        }
        // 枚举皮肤变体交给图片校验淘汰；复杂资源名（含 #/$）原样即完整文件主体；
        final base = avg.replaceFirst(RegExp(r'_\d+$'), '');
        final variants = <String>{
          avg,
          if (base != avg) '${base}_2',
          if (base != avg) '${base}_3',
          if (base != avg) '${base}_4',
        };
        for (final variant in variants) {
          person.artCandidates.add({
            'kind': 'avg',
            'url': mediaUri('Avg_$variant.png').toString(),
            'verified': false,
          });
        }
      }
      final aliases = spec['aliases'];
      if (aliases != null) {
        for (final alias in array(
          aliases,
          'npc_extra aliases',
        ).cast<String>()) {
          _register(alias, id);
        }
      }
    }
  }

  void loadStories(Map<String, dynamic> source) {
    var order = 0;
    for (final value in source.values) {
      final group = object(value, '剧情分组');
      for (final value in array(group['infoUnlockDatas'], 'infoUnlockDatas')) {
        final story = object(value, '剧情条目');
        final path = story['storyTxt'] as String? ?? '';
        if (path.isEmpty) continue;
        if (!RegExp(r'^[a-zA-Z0-9_/-]+$').hasMatch(path) ||
            path
                .split('/')
                .any((segment) => segment.isEmpty || segment == '..')) {
          throw FormatException('不安全的剧情路径：$path');
        }
        if (stories.containsKey(path)) {
          duplicateStoryEntries++;
          continue;
        }
        stories[path] = {
          'group': group['entryType'],
          'chapter': group['name'],
          'code': story['storyCode'] ?? '',
          'name': story['storyName'] ?? '',
          'tag': story['avgTag'] ?? '',
          'order': order++,
        };
      }
    }
    if (stories.isEmpty) throw const FormatException('剧情目录为空');
  }

  void _touchAvgKey(String key, String story) {
    // char_empty 是清台占位，不是资源。
    if (key == 'char_empty') return;
    final usage = avgKeyUsage.putIfAbsent(
      key,
      () => {'stories': <String>{}, 'speakers': <String, int>{}},
    );
    (usage['stories'] as Set<String>).add(story);
  }

  void scanStory(String path, List<int> bytes) {
    final metadata = stories[path];
    if (metadata == null) throw FormatException('剧情不在目录中：$path');
    if (_processedStories.contains(path)) throw FormatException('重复扫描剧情：$path');
    final script = StoryScript.parse(utf8.decode(bytes));
    metadata['scriptHash'] = sha256.convert(bytes).toString();
    final perPerson = <String, List<Map<String, dynamic>>>{};
    // 跟踪舞台立绘状态（语义对齐播放器的 character/charslot 处理），
    // 为未归属说话人积累“说话时台上是谁”的共现证据。
    final stageNames = <String, String>{};
    for (var index = 0; index < script.commands.length; index++) {
      final command = script.commands[index];
      if (command.tag == 'character') {
        final first = command.value('name');
        final second = command.value('name2');
        if (first.isEmpty && second.isEmpty) {
          stageNames.clear();
        } else {
          if (first.isNotEmpty) _touchAvgKey(first, path);
          if (second.isNotEmpty) _touchAvgKey(second, path);
          if (second.isEmpty) {
            stageNames
              ..removeWhere((slot, _) => slot != 'm')
              ..remove('r');
            if (first.isNotEmpty) stageNames['m'] = first;
          } else {
            stageNames
              ..remove('m')
              ..removeWhere((slot, _) => slot == 'l' || slot == 'r');
            if (first.isNotEmpty) stageNames['l'] = first;
            if (second.isNotEmpty) stageNames['r'] = second;
          }
        }
      } else if (command.tag == 'charslot') {
        final rawSlot = command.value('slot').trim().toLowerCase();
        final name = command.value('name');
        if (rawSlot.isEmpty) {
          stageNames.clear();
        } else if (name == 'char_empty') {
          stageNames.remove(rawSlot);
        } else if (name.isNotEmpty) {
          _touchAvgKey(name, path);
          stageNames[rawSlot] = name;
        }
      }
      if (command.tag != 'dialogue' || command.text.trim().isEmpty) continue;
      final name = normalizedName(command.value('name'));
      if (name.isEmpty) continue;
      namedLines++;
      speakerLines.update(name, (value) => value + 1, ifAbsent: () => 1);
      for (final key in stageNames.values) {
        // char_empty 是清台占位，未入 avgKeyUsage，也不构成共现证据。
        if (key == 'char_empty') continue;
        final usage = avgKeyUsage[key]!;
        (usage['speakers'] as Map<String, int>).update(
          name,
          (value) => value + 1,
          ifAbsent: () => 1,
        );
      }
      if (blocklist.contains(name)) {
        blockedLines++;
        continue;
      }
      final id = _speakerIds[name];
      if (id == null) {
        final item = unmatched.putIfAbsent(
          name,
          () => {
            'name': name,
            'lineCount': 0,
            'sampleStory': path,
            'sampleText': command.text,
            'stories': <String>{},
            'avgKeys': <String, int>{},
          },
        );
        item['lineCount'] = (item['lineCount'] as int) + 1;
        (item['stories'] as Set<String>).add(path);
        for (final key in stageNames.values) {
          (item['avgKeys'] as Map<String, int>).update(
            key,
            (value) => value + 1,
            ifAbsent: () => 1,
          );
        }
        continue;
      }
      matchedLines++;
      perPerson.putIfAbsent(id, () => []).add({
        'commandIndex': index,
        'line': command.line,
        'speaker': name,
        'text': command.text,
      });
    }
    for (final entry in perPerson.entries) {
      final lines = entry.value;
      final interior = lines
          .skip(1)
          .take(lines.length > 2 ? lines.length - 2 : 0);
      final longest = interior.isEmpty
          ? null
          : interior.reduce(
              (a, b) =>
                  (b['text'] as String).runes.length >=
                      (a['text'] as String).runes.length
                  ? b
                  : a,
            );
      final snippets = {lines.first, lines.last, ?longest}.toList()
        ..sort(
          (a, b) =>
              (a['commandIndex'] as int).compareTo(b['commandIndex'] as int),
        );
      people[entry.key]!.appearances.add({
        'story': path,
        'lineCount': lines.length,
        'snippets': snippets,
      });
    }
    _processedStories.add(path);
  }

  void sortAppearances() {
    for (final person in people.values) {
      person.appearances.sort(
        (a, b) => (stories[a['story']]!['order'] as int).compareTo(
          stories[b['story']]!['order'] as int,
        ),
      );
    }
  }

  List<Map<String, dynamic>> get includedPeople =>
      people.values
          .where((person) => person.profile.isNotEmpty || person.lineCount > 0)
          .map((person) => person.toIndex())
          .toList()
        ..sort((a, b) => (a['id'] as String).compareTo(b['id'] as String));

  /// 报告与 CSV 只能拿到可序列化的副本：Set/内部结构不得直接进 JSON。
  List<Map<String, dynamic>> get unmatchedSpeakers =>
      [
        for (final item in unmatched.values)
          {
            ...{
              'name': item['name'],
              'lineCount': item['lineCount'],
              'sampleStory': item['sampleStory'],
              'sampleText': item['sampleText'],
              'avgKeys': item['avgKeys'],
            },
            'stories':
                (item['stories'] as Set<String>? ?? const <String>{}).toList()
                  ..sort(),
          },
      ]..sort((a, b) {
        final count = (b['lineCount'] as int).compareTo(a['lineCount'] as int);
        return count != 0
            ? count
            : (a['name'] as String).compareTo(b['name'] as String);
      });

  Map<String, dynamic> statistics() {
    final top = speakerLines.entries.toList()
      ..sort((a, b) {
        final count = b.value.compareTo(a.value);
        return count != 0 ? count : a.key.compareTo(b.key);
      });
    final top200 = top.take(200);
    final topLines = top200.fold(0, (sum, item) => sum + item.value);
    final topMatched = top200
        .where(
          (item) =>
              !blocklist.contains(item.key) &&
              _speakerIds.containsKey(item.key),
        )
        .fold(0, (sum, item) => sum + item.value);
    // 门禁按标准形态统计取图；一人靠异格/剧情立绘兑底会在报告中单独点名。
    final operators = people.values
        .where((person) => person.kind == 'operator')
        .toList();
    var baseCovered = 0;
    var fallbackPortraits = 0;
    for (final person in operators) {
      final baseId = person.forms.firstOrNull?['id'];
      final hasBase =
          baseId != null &&
          person.artCandidates.any(
            (art) =>
                art['formId'] == baseId &&
                art['kind'] == 'elite0' &&
                art['verified'] == true,
          );
      if (hasBase) {
        baseCovered++;
      } else if (person.portrait != null) {
        fallbackPortraits++;
      }
    }
    return {
      'people': includedPeople.length,
      'operators': includedPeople
          .where((person) => person['kind'] == 'operator')
          .length,
      'npcs': includedPeople.where((person) => person['kind'] == 'npc').length,
      'forms': people.values.fold(
        0,
        (sum, person) => sum + person.forms.length,
      ),
      'manualFormMerges': formMergeCount,
      'officialPatchForms': patchFormCount,
      'expectedStories': stories.length,
      'scannedStories': _processedStories.length,
      'duplicateStoryEntries': duplicateStoryEntries,
      'namedLines': namedLines,
      'matchedLines': matchedLines,
      'blockedLines': blockedLines,
      'unmatchedLines': namedLines - matchedLines - blockedLines,
      'unmatchedSpeakers': unmatched.length,
      'namedLineCoverage': namedLines == 0 ? null : matchedLines / namedLines,
      'top200NamedLineCoverage': topLines == 0 ? null : topMatched / topLines,
      'baseFormPortraitCoverage': operators.isEmpty
          ? 0
          : baseCovered / operators.length,
      'operatorsWithFallbackPortrait': fallbackPortraits,
      'artVerification': 'not_run',
    };
  }
}

String csvCell(Object? value) {
  var text = value?.toString() ?? '';
  if (RegExp(r'^[=+@\-\t\r]').hasMatch(text)) text = "'$text";
  return '"${text.replaceAll('"', '""')}"';
}

/// 首行 BOM：这两份表用于 Excel 人工查询，避免中文乱码。
String peopleLookupCsv(CharacterCatalog catalog) {
  final included = catalog.includedPeople.map((p) => p['id']).toSet();
  final rows = [
    [
      'name',
      'id',
      'kind',
      'faction',
      'aliases',
      'lineCount',
      'storyCount',
      'formCount',
      'inIndex',
      'detailFile',
    ],
    for (final person
        in catalog.people.values.toList()..sort((a, b) => a.id.compareTo(b.id)))
      [
        person.name,
        person.id,
        person.kind,
        person.faction,
        person.aliases.join(';'),
        person.lineCount,
        person.appearances.length,
        person.forms.length,
        included.contains(person.id) ? 'yes' : 'no',
        person.id.startsWith('op:') ? detailFilename(person.id) : '',
      ],
  ];
  return '\uFEFF${rows.map((r) => r.map(csvCell).join(',')).join('\r\n')}\r\n';
}

String avgKeysCsv(CharacterCatalog catalog) {
  // 从已存在人物的立绘候选反解 key 绑定；复杂资源名按解码后的文件主体。
  final binding = <String, List<String>>{};
  for (final person in catalog.people.values) {
    for (final art in person.artCandidates) {
      if (art['kind'] != 'avg') continue;
      final filename = Uri.parse(art['url'] as String).pathSegments.last;
      final match = RegExp(r'^Avg_(.+)\.png$').firstMatch(filename);
      if (match != null) {
        binding.putIfAbsent(match.group(1)!, () => []).add(person.name);
      }
    }
  }
  // key 口径 = 剧本中登场过的 key ∪ 已绑定在人物卡上的 key；
  // 后者可能从未在台词处直接登台（如一览页立绘），查询表必须完整。
  final keys = {...catalog.avgKeyUsage.keys, ...binding.keys}.toList()..sort();
  String topSpeakers(Map<String, dynamic> usage) {
    final speakers = (usage['speakers'] as Map<String, int>).entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    return speakers.take(3).map((e) => '${e.key}x${e.value}').join(';');
  }

  final rows = [
    ['key', 'useStories', 'coSpeakers', 'topCoSpeakers', 'boundTo'],
    for (final key in keys)
      [
        key,
        (catalog.avgKeyUsage[key]?['stories'] as Set?)?.length ?? 0,
        (catalog.avgKeyUsage[key]?['speakers'] as Map?)?.length ?? 0,
        catalog.avgKeyUsage[key] == null
            ? ''
            : topSpeakers(catalog.avgKeyUsage[key]!),
        binding[key]?.join(';') ?? '',
      ],
  ];
  return '\uFEFF${rows.map((r) => r.map(csvCell).join(',')).join('\r\n')}\r\n';
}

String unmatchedCsv(List<Map<String, dynamic>> rows) => [
  'name,lineCount,stories,sampleStory,sampleText,avgKeys,candidate,confidence',
  for (final row in rows)
    [
      row['name'],
      row['lineCount'],
      (row['stories'] as List? ?? const []).length,
      row['sampleStory'],
      row['sampleText'],
      ((row['avgKeys'] as Map? ?? const {}).entries.toList()..sort((a, b) {
            final count = (b.value as int).compareTo(a.value as int);
            return count != 0
                ? count
                : (a.key as String).compareTo(b.key as String);
          }))
          .take(3)
          .map((entry) => '${entry.key}x${entry.value}')
          .join(';'),
      '',
      '',
    ].map(csvCell).join(','),
  '',
].join('\r\n');

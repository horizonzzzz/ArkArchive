import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

part 'editor_material_groups.dart';

class MaterialMetadata {
  const MaterialMetadata({
    this.personId,
    this.sharedPersonIds = const [],
    this.label = '',
    this.category = '',
    this.aliases = const [],
    this.summary = '',
    this.tags = const [],
    this.expressions = const {},
    this.stories = const [],
    this.scriptCount = 0,
  });
  factory MaterialMetadata.fromJson(Map<String, dynamic> json) =>
      MaterialMetadata(
        personId: json['personId'] as String?,
        sharedPersonIds: List.unmodifiable(
          (json['sharedPersonIds'] as List? ?? const []).map(
            (e) => e.toString(),
          ),
        ),
        label: json['label'] as String? ?? '',
        category: json['category'] as String? ?? '',
        aliases: List.unmodifiable(json['aliases'] as List? ?? const []),
        summary: json['summary'] as String? ?? '',
        tags: List.unmodifiable(json['tags'] as List? ?? const []),
        expressions: Map.unmodifiable(
          (json['expressions'] as Map? ?? const {}).map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          ),
        ),
        stories: List.unmodifiable(json['stories'] as List? ?? const []),
        scriptCount: json['scriptCount'] as int? ?? 0,
      );
  final String? personId;
  final List<String> sharedPersonIds;
  final String label, category, summary;
  final List<String> aliases, tags, stories;
  final Map<String, String> expressions;
  final int scriptCount;

  String get source => stories.isEmpty
      ? ''
      : '出自：${stories.take(2).join('、')}${scriptCount > 1 ? ' 等 $scriptCount 篇' : ''}';
}

class EditorMaterialIndexData {
  const EditorMaterialIndexData({
    this.characterArt = const {},
    this.backgrounds = const {},
    this.cgs = const {},
    this.audio = const {},
    this.thresholds = const {},
  });
  factory EditorMaterialIndexData.fromJson(Map<String, dynamic> json) {
    if (json['schema'] != 1) throw const FormatException('素材索引版本不支持');
    Map<String, MaterialMetadata> table(String name) => Map.unmodifiable(
      (json[name] as Map<String, dynamic>? ?? const {}).map(
        (k, v) => MapEntry(
          k.toLowerCase(),
          MaterialMetadata.fromJson(v as Map<String, dynamic>),
        ),
      ),
    );
    return EditorMaterialIndexData(
      characterArt: table('characterArt'),
      backgrounds: table('backgrounds'),
      cgs: table('cgs'),
      audio: table('audio'),
      thresholds: Map.unmodifiable(json['thresholds'] as Map? ?? const {}),
    );
  }
  final Map<String, MaterialMetadata> characterArt, backgrounds, cgs, audio;
  final Map<String, int> thresholds;
}

class EditorMaterialRepository {
  EditorMaterialRepository({AssetBundle? bundle})
    : _bundle = bundle ?? rootBundle;
  final AssetBundle _bundle;
  Future<EditorMaterialIndex>? _pending;
  Future<EditorMaterialIndex> load() => _pending ??= _load();

  Future<EditorMaterialIndex> _load() async {
    // 两份资产独立降级，避免单个索引损坏导致整页素材无法选择。
    final people = _people();
    var data = const EditorMaterialIndexData();
    try {
      final text = await _bundle.loadString(
        'assets/editor/material_index.json',
        cache: false,
      );
      data = EditorMaterialIndexData.fromJson(
        jsonDecode(text) as Map<String, dynamic>,
      );
    } catch (_) {
      // 仍可使用人物档案和资源目录。
    }
    return EditorMaterialIndex(data: data, characters: await people);
  }

  Future<CharacterIndex?> _people() async {
    try {
      return await CharacterRepository(bundle: _bundle).loadIndex();
    } catch (_) {
      return null;
    }
  }
}

class EditorMaterialDetails {
  const EditorMaterialDetails({
    required this.rawKey,
    required this.label,
    required this.category,
    this.subtitle = '',
    this.summary = '',
    this.expressionLabel = '',
    this.aliases = const [],
    this.tags = const [],
    this.stories = const [],
    this.personId,
    this.sharedPersonIds = const [],
    this.scriptCount = 0,
  });
  final String rawKey, label, category, subtitle, summary, expressionLabel;
  final String? personId;
  final List<String> sharedPersonIds;
  final List<String> aliases, tags, stories;
  final int scriptCount;
}

class EditorMaterialItem {
  EditorMaterialItem({
    required this.key,
    required this.label,
    required this.category,
    required Iterable<String> terms,
    this.localAsset,
    this.common = false,
    this.scriptCount = 0,
    this.named = false,
    this.summary = '',
    this.tags = const [],
    this.semanticLabel = '',
    this._subtitle = '',
    this._loadAppearances,
    this._bases = const {},
  }) : searchText = [key, label, ...terms].join('\n').toLowerCase();
  final String key, label, category, searchText, _subtitle;
  final int scriptCount;
  final String summary, semanticLabel;
  final List<String> tags;
  final bool named, common;
  final EditorAsset? localAsset;
  final Set<String> _bases;
  final List<EditorAppearance> Function()? _loadAppearances;
  late final List<EditorAppearance> appearances =
      _loadAppearances?.call() ?? const [];
  late final String subtitle = _description();
  String _description() {
    if (appearances.isEmpty) return _subtitle;
    final count = appearances.fold(0, (n, a) => n + a.variants.length);
    return [
      if (_subtitle.isNotEmpty) _subtitle,
      if (appearances.length > 1) '${appearances.length} 形象',
      '$count 差分',
    ].join(' · ');
  }

  bool matches(String query) => searchText.contains(query.trim().toLowerCase());
  bool containsKey(String current) => _bases.isEmpty
      ? key.toLowerCase() == current.trim().toLowerCase()
      : _bases.contains(_base(current));
}

final _suffix = RegExp(r'[#@$]');
String _base(String key) => key.trim().toLowerCase().split(_suffix).first;

/// 语义只参与展示和检索，写回与资源解析始终使用原始键。
class EditorMaterialIndex {
  EditorMaterialIndex({
    this.data = const EditorMaterialIndexData(),
    CharacterIndex? characters,
  }) {
    for (final p in characters?.people ?? const <CharacterSummary>[]) {
      _people[p.id] = p;
      if (!p.isOperator) continue;
      for (final id in [p.id, ...p.forms.map((f) => f.id)]) {
        _operators[id.toLowerCase().replaceFirst('op:', '')] = p;
      }
    }
  }
  final EditorMaterialIndexData data;
  final _people = <String, CharacterSummary>{};
  final _operators = <String, CharacterSummary>{};
  final _groups = Expando<List<EditorMaterialItem>>();

  CharacterSummary? _person(String base) {
    final meta = data.characterArt[base];
    // 已审核的不归属、冲突键不能被轻量前缀规则重新绑定。
    if (meta != null) return _people[meta.personId];
    if (base.startsWith('avg_npc_')) return null;
    var id = base.replaceFirst(RegExp(r'^avg_(?:char_)?'), 'char_');
    while (id.isNotEmpty) {
      final p = _operators[id];
      if (p != null) return p;
      final cut = id.lastIndexOf('_');
      if (cut < 0) break;
      id = id.substring(0, cut);
    }
    return null;
  }

  EditorMaterialDetails describe({
    required FieldType type,
    required String key,
    EditorAsset? localAsset,
  }) {
    if (localAsset != null || key.startsWith('local_')) {
      return EditorMaterialDetails(
        rawKey: key,
        label: localAsset?.name ?? key,
        category: '本地上传',
      );
    }
    final normalized = key.trim().toLowerCase();
    final character = type == FieldType.character;
    final base = character ? _base(key) : normalized;
    final meta =
        switch (type) {
          FieldType.character => data.characterArt[base],
          FieldType.background => data.backgrounds[base],
          FieldType.cg => data.cgs[base],
          FieldType.sound || FieldType.music => data.audio[base],
          _ => null,
        } ??
        const MaterialMetadata();
    final person = character ? _person(base) : null;
    final sharedPeople = character
        ? [
            for (final id in meta.sharedPersonIds)
              if (_people[id] != null) _people[id]!,
          ]
        : const <CharacterSummary>[];
    final suffix = character ? key.trim().substring(base.length) : '';
    final expression = suffix.startsWith('#')
        ? '表情 ${suffix.substring(1)}'
        : suffix;
    final expressionLabel = character
        ? _lookupExpressionLabel(meta.expressions, suffix)
        : '';
    final isCg = type == FieldType.cg;
    final isMusic = type == FieldType.music;
    final readable = character || type == FieldType.background || isCg;
    // CG 画面多含特定剧情角色与情节，AI 泛化命名在卡片标题上观感突兀；
    // 人工界面保留顶部 CG 分类筛选，仅卡片标题保持原键可读名，完整 AI 元数据仍供 Agent 与搜索使用。
    // 音乐仅展示原始键名与来源分类，不使用按键名 token 机械翻译的中文标题。
    final name =
        person?.name ??
        (!isCg && !isMusic && meta.label.isNotEmpty
            ? meta.label
            : readable
            ? readableKey(
                character ? key.trim().substring(0, base.length) : key,
              )
            : key);
    return EditorMaterialDetails(
      rawKey: key,
      label: expression.isEmpty ? name : '$name · $expression',
      subtitle: meta.source,
      summary: meta.summary,
      expressionLabel: expressionLabel,
      category: person?.isOperator == true
          ? '干员'
          : person != null && (person.kind == 'npc' || person.kind == 'enemy')
          ? 'NPC·敌人'
          : isMusic
          ? musicCategoryForPath(key)
          : meta.category.isEmpty
          ? '其他'
          : meta.category,
      aliases: [
        base,
        if (isCg && meta.label.isNotEmpty) meta.label,
        ...meta.aliases,
        if (person != null) ...[
          person.id,
          person.appellation,
          person.faction,
          ...person.aliases,
          ...person.forms.map((f) => f.name),
        ],
        for (final shared in sharedPeople) ...[
          shared.id,
          shared.name,
          shared.appellation,
          ...shared.aliases,
          ...shared.forms.map((f) => f.name),
        ],
      ],
      tags: meta.tags,
      stories: meta.stories,
      scriptCount: meta.scriptCount,
      personId: person?.id,
      sharedPersonIds: [for (final shared in sharedPeople) shared.id],
    );
  }

  static String _lookupExpressionLabel(
    Map<String, String> expressions,
    String suffix,
  ) {
    if (expressions.isEmpty) return '';
    if (suffix.isEmpty) return expressions['#1'] ?? '';
    final direct = expressions[suffix];
    if (direct != null) return direct;
    // 兼容 `#N$1` 与 `$N` 写法。
    final bodyOne = RegExp(r'^(#\d+)\$1$').firstMatch(suffix);
    if (bodyOne != null) return expressions[bodyOne[1]!] ?? '';
    final bareBody = RegExp(r'^\$(\d+)$').firstMatch(suffix);
    if (bareBody != null) {
      final b = bareBody[1]!;
      return expressions[b == '1' ? '#1' : '#1\$$b'] ?? '';
    }
    return '';
  }

  List<EditorMaterialItem> buildCharacterGroups(
    MediaCatalog catalog,
    Map<String, EditorAsset> local,
  ) => [
    ..._localItems(local, true),
    ...(_groups[catalog] ??= _buildGroups(this, catalog)),
  ];

  Iterable<EditorMaterialItem> _localItems(
    Map<String, EditorAsset> local,
    bool image,
  ) sync* {
    for (final asset in local.values) {
      if (asset.isImage == image) {
        yield EditorMaterialItem(
          key: asset.key,
          label: '本地 · ${asset.name}',
          category: '本地上传',
          terms: const [],
          localAsset: asset,
        );
      }
    }
  }

  List<EditorMaterialItem> buildFlatItems(
    FieldType type,
    MediaCatalog catalog,
    Map<String, EditorAsset> local, {
    Iterable<String> cgs = const [],
    Iterable<String> effects = const [],
  }) {
    final sources = <String, String>{};
    switch (type) {
      case FieldType.background:
        for (final k in {
          ...data.backgrounds.keys,
          ...catalog.backgroundPpu.keys.map((key) => key.toLowerCase()),
        }) {
          sources[k] = '';
        }
      case FieldType.cg:
        for (final k in {
          ...data.cgs.keys,
          ...cgs.map((k) => k.toLowerCase()),
        }) {
          sources[k] = '';
        }
      case FieldType.fx:
        for (final k in effects) {
          sources[k] = '';
        }
      case FieldType.music || FieldType.sound:
        for (final key in data.audio.keys) {
          if (key.startsWith(r'$')) continue;
          final uri = catalog.audio(key);
          if (uri != null &&
              uri.path.toLowerCase().contains('/music/') ==
                  (type == FieldType.music)) {
            sources[key] = '';
          }
        }
        for (final e in catalog.variables.entries) {
          final key = '\$${e.key}';
          final uri = catalog.audio(key);
          if (uri == null ||
              uri.path.toLowerCase().contains('/music/') !=
                  (type == FieldType.music)) {
            continue;
          }
          sources[key] = e.value.toString();
        }
      default:
        return const [];
    }
    final minimum = switch (type) {
      FieldType.background =>
        data.thresholds['commonBackgroundMinScripts'] ?? 20,
      FieldType.cg => data.thresholds['commonCgMinScripts'] ?? 3,
      _ => null,
    };
    final isMusic = type == FieldType.music;
    final items =
        sources.entries.map((e) {
          final d = describe(type: type, key: e.key);
          final category = isMusic
              ? musicCategoryForPath(e.value.isNotEmpty ? e.value : e.key)
              : d.category;
          return EditorMaterialItem(
            key: e.key,
            label: isMusic ? e.key : d.label,
            category: category,
            subtitle: isMusic
                ? d.subtitle
                : [
                    if (d.subtitle.isNotEmpty) d.subtitle,
                    if (e.value.isNotEmpty) e.value,
                  ].join(' · '),
            terms: [
              ...d.aliases,
              ...d.tags,
              if (d.summary.isNotEmpty) d.summary,
              ...d.stories,
              e.value,
            ],
            scriptCount: d.scriptCount,
            summary: d.summary,
            tags: d.tags,
            semanticLabel: type == FieldType.cg
                ? data.cgs[e.key]?.label ?? ''
                : '',
            // 纯色/光效背景多用于黑场、白闪等转场，单独保留在分类栏，不挤占「常用」前排。
            common:
                minimum != null &&
                d.scriptCount >= minimum &&
                !(type == FieldType.background && d.category == '纯色·光效'),
            named: isMusic
                ? category != '其他'
                : d.category != '其他' || d.label != readableKey(e.key),
          );
        }).toList()..sort(
          (a, b) => _compare(
            a.scriptCount,
            b.scriptCount,
            a.named,
            b.named,
            a.label,
            b.label,
            a.key,
            b.key,
          ),
        );
    return [
      if (type != FieldType.fx)
        ..._localItems(
          local,
          type == FieldType.background || type == FieldType.cg,
        ),
      ...items,
    ];
  }

  List<String> categories(FieldType type, List<EditorMaterialItem> items) {
    final present = items.map((e) => e.category).toSet();
    return [
      '全部',
      if (items.any((e) => e.common)) '常用',
      for (final name in [
        '干员',
        'NPC·敌人',
        '室内·建筑',
        '城邦·街景',
        '自然·野外',
        '废墟·战场',
        '人物特写',
        '群像互动',
        '场景风光',
        '战斗动作',
        '物件意象',
        '纯色·光效',
        '剧情',
        '关卡',
        '系统·活动',
      ])
        if (present.remove(name)) name,
      ...present.where((k) => k != '其他' && k != '本地上传'),
      if (present.contains('本地上传')) '本地上传',
      if (present.contains('其他')) '其他',
    ];
  }

  static String readableKey(String key) => key
      .replaceAllMapped(RegExp(r'([a-z])([A-Z])'), (m) => '${m[1]} ${m[2]}')
      .replaceAll('_', ' ');
}

/// 依据官方音乐路径或键名前缀判断来源分类，不做情绪猜测。
///
/// 先匹配 `m_avg` / `m_dia` 前缀与 `avg` 目录，避免
/// `m_avg_DecisiveBattle`、`m_avg_batmeeting` 因含 `bat` 被误归入关卡。
String musicCategoryForPath(String path) {
  final normalized = path.trim().toLowerCase().replaceAll('\\', '/');
  if (normalized.isEmpty) return '其他';
  final segments = normalized.split('/');
  final name = segments.last;
  if (name.startsWith('m_avg') || name.startsWith('m_dia')) {
    return '剧情';
  }
  if (segments.length >= 2 && segments[segments.length - 2] == 'avg') {
    return '剧情';
  }
  if (name.startsWith('m_bat') ||
      name.startsWith('m_boss') ||
      name.contains('_bat')) {
    return '关卡';
  }
  if (name.startsWith('m_sys') || name.contains('_sys')) {
    return '系统·活动';
  }
  return '其他';
}

int _compare(
  int a,
  int b,
  bool namedA,
  bool namedB,
  String labelA,
  String labelB,
  String keyA,
  String keyB,
) {
  if (a != b) return b.compareTo(a);
  if (namedA != namedB) return namedA ? -1 : 1;
  final byLabel = labelA.compareTo(labelB);
  return byLabel != 0 ? byLabel : keyA.compareTo(keyB);
}

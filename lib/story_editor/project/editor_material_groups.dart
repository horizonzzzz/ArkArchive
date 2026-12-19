part of 'editor_material_index.dart';

class EditorVariant {
  EditorVariant(this.key, this.label, this.subtitle)
    : _keys = {key.toLowerCase()};
  final String key, label, subtitle;
  final Set<String> _keys;
  bool containsKey(String current) =>
      _keys.contains(current.trim().toLowerCase());
}

class EditorAppearance {
  EditorAppearance(this.key, this.label, this.stories, this.variants);
  final String key, label;
  final List<String> stories;
  final List<EditorVariant> variants;
  bool containsKey(String current) =>
      variants.any((v) => v.containsKey(current));
}

typedef _Art = ({String key, EditorMaterialDetails details});
typedef _Signature = (Uri, Uri?, Rect?);

class _Group {
  final List<_Art> art = [];
  int count = 0;
  EditorMaterialDetails get details => art.first.details;
  bool get named => details.personId != null;
  String get key => art.first.key;

  void add(_Art entry) {
    art.add(entry);
    count += entry.details.scriptCount;
  }
}

List<EditorMaterialItem> _buildGroups(
  EditorMaterialIndex index,
  MediaCatalog catalog,
) {
  final byId = <String, _Group>{};
  for (final e in catalog.characters.entries) {
    // 上游有仅声明 bodies 而没有可解析差分的占位记录。
    if (e.key.toLowerCase() == 'char_empty' ||
        e.value is! Map ||
        e.value['array'] is! List ||
        (e.value['array'] as List).isEmpty) {
      continue;
    }
    final d = index.describe(type: FieldType.character, key: e.key);
    (byId[d.personId ?? e.key] ??= _Group()).add((key: e.key, details: d));
  }
  final groups = byId.values.toList();
  for (final group in groups) {
    group.art.sort(
      (a, b) => _compare(
        a.details.scriptCount,
        b.details.scriptCount,
        a.key.toLowerCase().startsWith('avg_'),
        b.key.toLowerCase().startsWith('avg_'),
        '',
        '',
        a.key,
        b.key,
      ),
    );
  }
  groups.sort(
    (a, b) => _compare(
      a.count,
      b.count,
      a.named,
      b.named,
      a.details.label,
      b.details.label,
      a.key,
      b.key,
    ),
  );
  final minimum = index.data.thresholds['commonCharacterMinScripts'] ?? 30;
  final top = index.data.thresholds['commonCharacterTopN'] ?? 40;
  return [
    for (final (rank, g) in groups.indexed)
      _groupItem(g, index, catalog, rank < top || g.count >= minimum),
  ];
}

EditorMaterialItem _groupItem(
  _Group group,
  EditorMaterialIndex index,
  MediaCatalog catalog,
  bool common,
) {
  final d = group.details;
  final p = index._people[d.personId];
  return EditorMaterialItem(
    key: group.key,
    label: d.label,
    category: d.category,
    common: common,
    scriptCount: group.count,
    named: group.named,
    subtitle: p == null
        ? d.subtitle
        : p.faction.isEmpty
        ? d.category
        : p.faction,
    terms: {
      ...d.aliases,
      for (final a in group.art) ...[a.key, ...a.details.stories],
    },
    bases: {for (final a in group.art) a.key.toLowerCase()},
    // 只在显示卡片计数或进入二级视图时解析图片，搜索不展开整份差分表。
    loadAppearances: () => _appearances(group.art, p, catalog),
  );
}

List<EditorAppearance> _appearances(
  List<_Art> art,
  CharacterSummary? person,
  MediaCatalog catalog,
) {
  final result = <EditorAppearance>[];
  final seen = <Map<_Signature, EditorVariant>>[];
  for (final a in art) {
    final byImage = _variants(catalog, a.key);
    if (byImage.isEmpty) continue;
    // 只有整套图片完全相同才折叠形象。保留的条目同时接受旧键与旧别名。
    final match = seen.indexWhere(
      (old) =>
          old.length == byImage.length && byImage.keys.every(old.containsKey),
    );
    if (match >= 0) {
      for (final e in byImage.entries) {
        seen[match][e.key]!._keys.addAll(e.value._keys);
      }
      continue;
    }
    seen.add(byImage);
    var label = '形象 ${result.length + 1}';
    if (person != null && person.forms.length > 1) {
      final normalized = a.key.toLowerCase().replaceFirst(
        RegExp(r'^avg_(?:char_)?'),
        'char_',
      );
      for (final form in person.forms) {
        final id = form.id.toLowerCase().replaceFirst('op:', '');
        if (form.name.isNotEmpty &&
            (normalized == id || normalized.startsWith('${id}_'))) {
          label = '${form.name} · $label';
          break;
        }
      }
    }
    result.add(
      EditorAppearance(
        a.key,
        label,
        a.details.stories,
        byImage.values.toList(),
      ),
    );
  }
  return result;
}

Map<_Signature, EditorVariant> _variants(MediaCatalog catalog, String base) {
  final variants = <_Signature, EditorVariant>{};
  final rows = catalog.characters[base]['array'] as List;
  void add(String key, String label, String suffix) {
    final art = catalog.character(key);
    if (art == null) return;
    final signature = (art.body, art.face, art.faceRect);
    (variants[signature] ??= EditorVariant(
      key,
      label,
      suffix,
    ))._keys.add(key.toLowerCase());
  }

  for (final (i, raw) in rows.indexed) {
    if (raw is! Map) continue;
    final number = (raw['index'] as int? ?? i) + 1;
    final body = (raw['body'] as int? ?? 0) + 1;
    final alias = raw['alias'] as String? ?? '';
    final label = '表情 $number${alias.isEmpty ? '' : ' · $alias'}';
    final suffix = '#$number${body > 1 ? '\$$body' : ''}';
    if (i == 0) add(base, label, '默认 · $suffix');
    add('$base$suffix', label, suffix);
    if (alias.isNotEmpty) add('$base@$alias', label, '@$alias');
    if (body == 1 && raw.containsKey('body')) {
      add('$base#$number\$1', label, suffix);
    }
    if (number == 1 && raw.containsKey('body')) {
      add('$base\$$body', label, suffix);
    }
    // 旧表以 name 后缀分组，#N 表示全局序号，#N$M 表示体内序号。
    if (!raw.containsKey('body')) {
      final legacy = RegExp(r'^(\d+)\$(\d+)$')
          .firstMatch(raw['name'] as String? ?? '');
      if (legacy != null) {
        add('$base#${legacy[1]}\$${legacy[2]}', label, suffix);
      }
    }
  }
  return variants;
}

/// 解析当前立绘键在对应形象下的去重差分序列及当前索引（内存零阻塞计算）。
({List<EditorVariant> variants, int index})? resolveCharacterVariants(
  MediaCatalog catalog,
  String currentKey,
) {
  final trimmed = currentKey.trim();
  if (trimmed.isEmpty ||
      trimmed.toLowerCase() == 'char_empty' ||
      trimmed.startsWith('local_')) {
    return null;
  }
  final targetBase = catalog.characterBase(trimmed) ?? _base(trimmed);
  if (targetBase.isEmpty) return null;
  String? matchedKey;
  for (final key in catalog.characters.keys) {
    if (key.toLowerCase() == targetBase) {
      matchedKey = key;
      break;
    }
  }
  if (matchedKey == null) return null;
  final raw = catalog.characters[matchedKey];
  if (raw is! Map || raw['array'] is! List || (raw['array'] as List).isEmpty) {
    return null;
  }
  final variants = _variants(catalog, matchedKey).values.toList();
  if (variants.isEmpty) return null;
  final index = variants.indexWhere((v) => v.containsKey(trimmed));
  if (index < 0) return null;
  return (variants: variants, index: index);
}

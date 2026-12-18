import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

final Uri _defaultAssetBase = Uri.parse('https://torappu.prts.wiki/assets/');

/// 导出阶段二人工复核所需的候选 CSV：
/// - `scene_candidates.csv`
/// - `bgm_stories.csv`
/// - `expression_candidates.csv`
///
/// 纯 Dart 实现，不依赖 `dart:ui`，仅用于人工复核，不生成情绪词或新索引。
Future<void> exportCandidates({
  required Map<String, dynamic> index,
  required Map<String, dynamic> catalog,
  required Directory output,
}) async {
  await output.create(recursive: true);

  final variables = _asStringMap(catalog['variables']);
  final characters = _asStringMap(catalog['characters']);
  final backgroundPpu = _asStringMap(catalog['backgroundPpu']);

  final backgrounds = _asStringMap(index['backgrounds']);
  final cgs = _asStringMap(index['cgs']);
  final audio = _asStringMap(index['audio']);
  final characterArt = _asStringMap(index['characterArt']);

  final sceneCsv = _buildSceneCandidatesCsv(
    backgrounds: backgrounds,
    cgs: cgs,
    backgroundPpu: backgroundPpu,
  );
  final bgmCsv = _buildBgmStoriesCsv(audio: audio, variables: variables);
  final expressionCsv = _buildExpressionCandidatesCsv(
    characterArt: characterArt,
    characters: characters,
  );

  await Future.wait([
    File('${output.path}${Platform.pathSeparator}scene_candidates.csv')
        .writeAsString(sceneCsv),
    File('${output.path}${Platform.pathSeparator}bgm_stories.csv')
        .writeAsString(bgmCsv),
    File('${output.path}${Platform.pathSeparator}expression_candidates.csv')
        .writeAsString(expressionCsv),
  ]);
}

String _buildSceneCandidatesCsv({
  required Map<String, dynamic> backgrounds,
  required Map<String, dynamic> cgs,
  required Map<String, dynamic> backgroundPpu,
}) {
  final rows = <_SceneRow>[];
  final seenBackgrounds = <String>{};

  for (final entry in backgrounds.entries) {
    final key = entry.key;
    seenBackgrounds.add(key.toLowerCase());
    final meta = _asStringMap(entry.value);
    rows.add(
      _SceneRow(
        key: key,
        type: 'background',
        scriptCount: _intValue(meta['scriptCount']),
        topStories: _topStories(meta['stories']),
        previewUrl: _imageUri(key, cg: false).toString(),
        currentLabel: _stringValue(meta['label']),
        currentCategory: _stringValue(meta['category']),
      ),
    );
  }

  for (final rawKey in backgroundPpu.keys) {
    final normalized = rawKey.toLowerCase();
    if (!seenBackgrounds.add(normalized)) continue;
    rows.add(
      _SceneRow(
        key: normalized,
        type: 'background',
        scriptCount: 0,
        topStories: '',
        previewUrl: _imageUri(normalized, cg: false).toString(),
        currentLabel: '',
        currentCategory: '',
      ),
    );
  }

  for (final entry in cgs.entries) {
    final key = entry.key;
    final meta = _asStringMap(entry.value);
    rows.add(
      _SceneRow(
        key: key,
        type: 'cg',
        scriptCount: _intValue(meta['scriptCount']),
        topStories: _topStories(meta['stories']),
        previewUrl: _imageUri(key, cg: true).toString(),
        currentLabel: _stringValue(meta['label']),
        currentCategory: _stringValue(meta['category']),
      ),
    );
  }

  rows.sort((a, b) {
    final byCount = b.scriptCount.compareTo(a.scriptCount);
    if (byCount != 0) return byCount;
    final byType = a.type.compareTo(b.type);
    if (byType != 0) return byType;
    return a.key.compareTo(b.key);
  });

  return _encodeCsv([
    [
      'key',
      'type',
      'scriptCount',
      'topStories',
      'previewUrl',
      'currentLabel',
      'currentCategory',
    ],
    for (final row in rows)
      [
        row.key,
        row.type,
        row.scriptCount,
        row.topStories,
        row.previewUrl,
        row.currentLabel,
        row.currentCategory,
      ],
  ]);
}

String _buildBgmStoriesCsv({
  required Map<String, dynamic> audio,
  required Map<String, dynamic> variables,
}) {
  final variableKeys = <String, String>{
    for (final key in variables.keys) key.toLowerCase(): key,
  };
  final rows = <_BgmRow>[];
  final seenKeys = <String>{};

  for (final entry in audio.entries) {
    final key = entry.key;
    seenKeys.add(key.toLowerCase());
    final meta = _asStringMap(entry.value);
    final resolved = _resolveAudio(
      key,
      variables: variables,
      variableKeys: variableKeys,
    );
    rows.add(
      _BgmRow(
        key: key,
        scriptCount: _intValue(meta['scriptCount']),
        topStories: _topStories(meta['stories']),
        resolvedPath: resolved.path,
        audioUrl: resolved.uri?.toString() ?? '',
      ),
    );
  }

  for (final rawVar in variables.keys) {
    final key = '\$${rawVar.toLowerCase()}';
    if (!seenKeys.add(key)) continue;
    final resolved = _resolveAudio(
      '\$$rawVar',
      variables: variables,
      variableKeys: variableKeys,
    );
    if (resolved.uri == null) continue;
    rows.add(
      _BgmRow(
        key: key,
        scriptCount: 0,
        topStories: '',
        resolvedPath: resolved.path,
        audioUrl: resolved.uri.toString(),
      ),
    );
  }

  rows.sort((a, b) {
    final byCount = b.scriptCount.compareTo(a.scriptCount);
    if (byCount != 0) return byCount;
    return a.key.compareTo(b.key);
  });

  return _encodeCsv([
    ['key', 'scriptCount', 'topStories', 'resolvedPath', 'audioUrl'],
    for (final row in rows)
      [
        row.key,
        row.scriptCount,
        row.topStories,
        row.resolvedPath,
        row.audioUrl,
      ],
  ]);
}

String _buildExpressionCandidatesCsv({
  required Map<String, dynamic> characterArt,
  required Map<String, dynamic> characters,
}) {
  final artByLowerKey = <String, Map<String, dynamic>>{
    for (final entry in characterArt.entries)
      entry.key.toLowerCase(): _asStringMap(entry.value),
  };

  final baseEntries = <_CharacterBaseEntry>[];
  for (final entry in characters.entries) {
    final baseKey = entry.key.toLowerCase();
    final data = _asStringMap(entry.value);
    final meta = artByLowerKey[baseKey] ?? const <String, dynamic>{};
    baseEntries.add(
      _CharacterBaseEntry(
        baseKey: baseKey,
        data: data,
        personId: _stringValue(meta['personId']),
        scriptCount: _intValue(meta['scriptCount']),
        topStories: _topStories(meta['stories']),
      ),
    );
  }

  baseEntries.sort((a, b) {
    final byCount = b.scriptCount.compareTo(a.scriptCount);
    if (byCount != 0) return byCount;
    return a.baseKey.compareTo(b.baseKey);
  });

  final rows = <List<Object?>>[
    [
      'baseKey',
      'variantKey',
      'alias',
      'personId',
      'scriptCount',
      'topStories',
      'bodyUrl',
      'faceUrl',
    ],
  ];

  for (final entry in baseEntries) {
    final items = (entry.data['array'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList();
    final groups = entry.data['groups'] as List? ?? const [];

    for (final item in items) {
      final alias = _stringValue(item['alias']);
      final variantKey = _variantKey(entry.baseKey, item, alias);
      final urls = _characterUrls(item, groups);
      rows.add([
        entry.baseKey,
        variantKey,
        alias,
        entry.personId,
        entry.scriptCount,
        entry.topStories,
        urls.bodyUrl,
        urls.faceUrl,
      ]);
    }
  }

  return _encodeCsv(rows);
}

String _variantKey(
  String baseKey,
  Map<String, dynamic> item,
  String alias,
) {
  final rawName = _stringValue(item['name']).trim();
  if (rawName.isNotEmpty) return rawName;
  final index = item['index'];
  if (index is num) {
    final idx = index.toInt() + 1;
    final body = (item['body'] as num?)?.toInt();
    if (body != null && body > 0) {
      return '$baseKey#$idx\$${body + 1}';
    }
    return '$baseKey#$idx';
  }
  if (alias.isNotEmpty) return '$baseKey@$alias';
  return baseKey;
}

({String bodyUrl, String faceUrl}) _characterUrls(
  Map<String, dynamic> item,
  List<dynamic> groups,
) {
  final group = (item['group'] as num?)?.toInt() ?? -1;
  if (group < 0) {
    final imagePath = item['image'];
    if (imagePath is String && imagePath.isNotEmpty) {
      return (bodyUrl: _characterUri(imagePath).toString(), faceUrl: '');
    }
    final name = item['name'];
    if (name is String && name.isNotEmpty) {
      return (bodyUrl: _cutinUri(name).toString(), faceUrl: '');
    }
    return (bodyUrl: '', faceUrl: '');
  }
  if (group >= groups.length) return (bodyUrl: '', faceUrl: '');
  final config = groups[group];
  if (config is! Map || config['mode'] != 'face_overlay') {
    return (bodyUrl: '', faceUrl: '');
  }
  final basePath = config['base'];
  final facePath = item['face'];
  return (
    bodyUrl: basePath is String && basePath.isNotEmpty
        ? _characterUri(basePath).toString()
        : '',
    faceUrl: facePath is String && facePath.isNotEmpty
        ? _characterUri(facePath).toString()
        : '',
  );
}

Uri _imageUri(String key, {required bool cg}) {
  final dir = cg ? 'images' : 'background';
  return _defaultAssetBase.resolve('avg/$dir/${key.toLowerCase()}.png');
}

Uri _characterUri(String path) => _defaultAssetBase.resolve(
  'avg/characters/${path.split('/').map(Uri.encodeComponent).join('/')}.png',
);

Uri _cutinUri(String key) {
  final filename = 'Avg_${key.toLowerCase().replaceAll('#', '-')}.png';
  final hash = md5.convert(utf8.encode(filename)).toString();
  return Uri.https(
    'media.prts.wiki',
    '/${hash[0]}/${hash.substring(0, 2)}/$filename',
  );
}

({String path, Uri? uri}) _resolveAudio(
  String rawKey, {
  required Map<String, dynamic> variables,
  required Map<String, String> variableKeys,
}) {
  final key = rawKey.trim();
  if (key.isEmpty) return (path: '', uri: null);
  final variable = key.startsWith(r'$') ? key.substring(1) : null;
  var path = variable == null
      ? key
      : (variables[variable] ?? variables[variableKeys[variable.toLowerCase()]])
            ?.toString();
  if (path == null) return (path: '', uri: null);
  if (path.startsWith('https://') || path.startsWith('http://')) {
    return (path: path, uri: Uri.tryParse(path));
  }
  if (path.startsWith('@')) {
    return (path: path, uri: _defaultAssetBase.resolve(path.substring(1)));
  }
  final lower = path.toLowerCase();
  if (!lower.startsWith('sound_beta_2/')) {
    return (path: path, uri: null);
  }
  final relative = lower.substring('sound_beta_2/'.length);
  final uri = _defaultAssetBase.resolve(
    'audio/${relative.split('/').map(Uri.encodeComponent).join('/')}.mp3',
  );
  return (path: path, uri: uri);
}

Map<String, dynamic> _asStringMap(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return {for (final e in value.entries) e.key.toString(): e.value};
  }
  return const <String, dynamic>{};
}

int _intValue(Object? value) => value is num ? value.toInt() : 0;

String _stringValue(Object? value) => value?.toString() ?? '';

String _topStories(Object? stories) {
  if (stories is! List) return '';
  return stories
      .take(3)
      .map((item) => item?.toString() ?? '')
      .where((item) => item.isNotEmpty)
      .join(';');
}

String _csvCell(Object? value) {
  var text = value?.toString() ?? '';
  if (RegExp(r'^[=+@\-\t\r]').hasMatch(text)) {
    text = "'$text";
  }
  return '"${text.replaceAll('"', '""')}"';
}

String _encodeCsv(List<List<Object?>> rows) {
  final body = rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
  return '\uFEFF$body\r\n';
}

class _SceneRow {
  const _SceneRow({
    required this.key,
    required this.type,
    required this.scriptCount,
    required this.topStories,
    required this.previewUrl,
    required this.currentLabel,
    required this.currentCategory,
  });

  final String key;
  final String type;
  final int scriptCount;
  final String topStories;
  final String previewUrl;
  final String currentLabel;
  final String currentCategory;
}

class _BgmRow {
  const _BgmRow({
    required this.key,
    required this.scriptCount,
    required this.topStories,
    required this.resolvedPath,
    required this.audioUrl,
  });

  final String key;
  final int scriptCount;
  final String topStories;
  final String resolvedPath;
  final String audioUrl;
}

class _CharacterBaseEntry {
  const _CharacterBaseEntry({
    required this.baseKey,
    required this.data,
    required this.personId,
    required this.scriptCount,
    required this.topStories,
  });

  final String baseKey;
  final Map<String, dynamic> data;
  final String personId;
  final int scriptCount;
  final String topStories;
}

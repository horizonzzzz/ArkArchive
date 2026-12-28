import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

const _help = '''剧情编辑器素材离线视觉打标工具（纯 Dart CLI）
dart run tool/editor_materials/tagger.dart [选项]
  --config FILE          配置文件路径，默认 .temp/material_tagger.json
  --model ID             覆盖配置中的 modelId
  --reasoning-effort VAL 覆盖思考强度（如 low / medium / none；none 表示不传）
  --scope LIST           打标范围：backgrounds,cgs,expressions（逗号分隔）或 all
  --pilot                试跑模式：分层抽样并输出到 .temp/material_tagger_pilot/，不修改 tool/data/
  --apply                全量/增量模式：写入断点缓存并合并到 tool/data/editor_scenes.json 与 editor_expressions.json
  --limit N              每个 scope 最多处理的条目数（试跑默认 12/12/6）
  --grid-size N          覆盖立绘表情对比网格每张最多格数（4–16，推荐 9）
  --keys k1,k2,...       仅处理指定的资源键（逗号分隔，小写匹配）
  --concurrency N        覆盖配置中的并发请求数（1–16）
  --force                忽略已有 summary/tags 或断点，强制重标
  --overwrite-curated    允许覆盖已有手工 label/category（默认保留已有手工 label）
  --cache-dir DIR        下载图片本地缓存目录，默认 .cache/editor-materials/tagger_images
  --checkpoint-dir DIR   断点续跑 JSONL 目录，默认 .temp/material_tagger_checkpoints
  --out-dir DIR          试跑输出目录，默认 .temp/material_tagger_pilot
  --help                 显示帮助
''';

const Set<String> kBackgroundCategories = {
  '室内·建筑',
  '城邦·街景',
  '自然·野外',
  '废墟·战场',
  '纯色·光效',
  '其他',
};

const Set<String> kCgCategories = {
  '人物特写',
  '群像互动',
  '战斗动作',
  '场景风光',
  '物件意象',
  '纯色·光效',
  '其他',
};

final Uri _assetBaseUri = Uri.parse('https://torappu.prts.wiki/assets/');

class TaggerConfig {
  const TaggerConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.modelId,
    this.allowLanHttp = false,
    this.reasoningEffort = '',
    this.concurrency = 4,
    this.timeoutSeconds = 120,
    this.maxRetries = 3,
    this.sceneBatchSize = 4,
    this.expressionGridSize = 16,
    this.imageMaxEdge = 512,
    this.jpegQuality = 82,
    this.scopes = const ['backgrounds', 'cgs', 'expressions'],
    this.characterMinScripts = 20,
    this.characterTopPersons = 80,
  });

  final String baseUrl;
  final String apiKey;
  final String modelId;
  final bool allowLanHttp;
  final String reasoningEffort;
  final int concurrency;
  final int timeoutSeconds;
  final int maxRetries;
  final int sceneBatchSize;
  final int expressionGridSize;
  final int imageMaxEdge;
  final int jpegQuality;
  final List<String> scopes;
  final int characterMinScripts;
  final int characterTopPersons;

  Uri resolveChatCompletionsUri() {
    final trimmed = baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    if (trimmed.isEmpty) {
      throw const FormatException('配置缺少 baseUrl');
    }
    final raw = trimmed.endsWith('/chat/completions')
        ? trimmed
        : '$trimmed/chat/completions';
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw FormatException('无效的 baseUrl：$baseUrl');
    }
    if (uri.scheme == 'http' && !allowLanHttp) {
      throw FormatException(
        'baseUrl 使用明文 http（$baseUrl），请先在配置中将 allowLanHttp 设为 true。',
      );
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw FormatException('不支持的协议：${uri.scheme}');
    }
    return uri;
  }

  static TaggerConfig load(
    String path, {
    Map<String, String>? env,
    String? modelOverride,
    String? reasoningEffortOverride,
    int? concurrencyOverride,
    int? gridSizeOverride,
    List<String>? scopesOverride,
  }) {
    final file = File(path);
    Map<String, dynamic> json = const {};
    if (file.existsSync()) {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) {
        throw FormatException('配置文件必须是 JSON 对象：$path');
      }
      json = decoded;
    }
    final e = env ?? Platform.environment;
    String pickStr(String envKey, String jsonKey, [String fallback = '']) {
      final ev = e[envKey]?.trim();
      if (ev != null && ev.isNotEmpty) return ev;
      final jv = json[jsonKey];
      return jv is String && jv.trim().isNotEmpty ? jv.trim() : fallback;
    }

    int pickInt(String jsonKey, int fallback, int minVal, int maxVal) {
      final raw = json[jsonKey];
      final v = raw is num ? raw.toInt() : fallback;
      return v.clamp(minVal, maxVal);
    }

    final scopes = scopesOverride ??
        ((json['scopes'] as List?)
                ?.map((s) => s.toString().trim().toLowerCase())
                .where((s) => s.isNotEmpty)
                .toList() ??
            const ['backgrounds', 'cgs', 'expressions']);

    String resolveReasoningEffort() {
      if (reasoningEffortOverride != null) {
        final v = reasoningEffortOverride.trim();
        return v.toLowerCase() == 'none' ? '' : v;
      }
      final ev = e['MATERIAL_TAGGER_REASONING_EFFORT']?.trim();
      if (ev != null) {
        return ev.toLowerCase() == 'none' ? '' : ev;
      }
      final jv = json['reasoningEffort'];
      return jv is String ? jv.trim() : '';
    }

    final config = TaggerConfig(
      baseUrl: pickStr('MATERIAL_TAGGER_BASE_URL', 'baseUrl'),
      apiKey: pickStr('MATERIAL_TAGGER_API_KEY', 'apiKey'),
      modelId: modelOverride != null && modelOverride.trim().isNotEmpty
          ? modelOverride.trim()
          : pickStr('MATERIAL_TAGGER_MODEL_ID', 'modelId'),
      allowLanHttp: json['allowLanHttp'] == true,
      reasoningEffort: resolveReasoningEffort(),
      concurrency: (concurrencyOverride ?? pickInt('concurrency', 4, 1, 16))
          .clamp(1, 16),
      timeoutSeconds: pickInt('timeoutSeconds', 120, 15, 600),
      maxRetries: pickInt('maxRetries', 3, 1, 8),
      sceneBatchSize: pickInt('sceneBatchSize', 4, 1, 8),
      expressionGridSize: (gridSizeOverride ??
              pickInt('expressionGridSize', 9, 4, 16))
          .clamp(4, 16),
      imageMaxEdge: pickInt('imageMaxEdge', 512, 256, 1024),
      jpegQuality: pickInt('jpegQuality', 82, 50, 95),
      scopes: scopes,
      characterMinScripts: pickInt('characterMinScripts', 20, 1, 1000),
      characterTopPersons: pickInt('characterTopPersons', 80, 0, 2000),
    );
    if (config.apiKey.isEmpty) {
      throw FormatException('配置缺少 apiKey（请在 $path 或环境变量中填写）');
    }
    if (config.modelId.isEmpty) {
      throw FormatException('配置缺少 modelId（请在 $path 或环境变量中填写）');
    }
    config.resolveChatCompletionsUri();
    return config;
  }
}

class TaggerOptions {
  TaggerOptions(List<String> args) {
    for (var i = 0; i < args.length; i++) {
      final key = args[i];
      if (const [
        '--help',
        '--pilot',
        '--apply',
        '--force',
        '--overwrite-curated',
      ].contains(key)) {
        flags.add(key);
      } else if (const [
        '--config',
        '--model',
        '--reasoning-effort',
        '--scope',
        '--limit',
        '--grid-size',
        '--keys',
        '--concurrency',
        '--cache-dir',
        '--checkpoint-dir',
        '--out-dir',
      ].contains(key)) {
        if (++i >= args.length || args[i].startsWith('--')) {
          throw FormatException('$key 缺少参数');
        }
        values[key] = args[i];
      } else {
        throw FormatException('未知选项：$key');
      }
    }
    if (pilot && apply) {
      throw const FormatException('--pilot 与 --apply 不能同时指定');
    }
  }

  final Map<String, String> values = {};
  final Set<String> flags = {};

  bool get help => flags.contains('--help');
  bool get pilot => flags.contains('--pilot');
  bool get apply => flags.contains('--apply');
  bool get force => flags.contains('--force');
  bool get overwriteCurated => flags.contains('--overwrite-curated');

  String get configPath => values['--config'] ?? '.temp/material_tagger.json';
  String? get modelOverride => values['--model'];
  String? get reasoningEffortOverride => values['--reasoning-effort'];
  String get cacheDir =>
      values['--cache-dir'] ?? '.cache/editor-materials/tagger_images';
  String get checkpointDir =>
      values['--checkpoint-dir'] ?? '.temp/material_tagger_checkpoints';
  String get pilotOutDir =>
      values['--out-dir'] ?? '.temp/material_tagger_pilot';

  int? get limit =>
      values.containsKey('--limit') ? int.parse(values['--limit']!) : null;
  int? get gridSize => values.containsKey('--grid-size')
      ? int.parse(values['--grid-size']!)
      : null;
  int? get concurrency => values.containsKey('--concurrency')
      ? int.parse(values['--concurrency']!)
      : null;

  List<String>? get scopeOverride {
    final raw = values['--scope']?.trim().toLowerCase();
    if (raw == null || raw.isEmpty) return null;
    if (raw == 'all') return const ['backgrounds', 'cgs', 'expressions'];
    return raw
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  Set<String> get keyFilter {
    final raw = values['--keys']?.trim();
    if (raw == null || raw.isEmpty) return const {};
    return raw
        .split(',')
        .map((s) => s.trim().toLowerCase())
        .where((s) => s.isNotEmpty)
        .toSet();
  }
}

/// 场景/CG 的视觉打标结构化输出。
class TaggedScene {
  const TaggedScene({
    required this.key,
    required this.kind,
    required this.label,
    required this.category,
    required this.aliases,
    required this.summary,
    required this.tags,
  });

  final String key;
  final String kind; // 'background' | 'cg'
  final String label;
  final String category;
  final List<String> aliases;
  final String summary;
  final List<String> tags;

  Map<String, dynamic> toDataEntry() => <String, dynamic>{
    if (label.isNotEmpty) 'label': label,
    if (category.isNotEmpty) 'category': category,
    if (aliases.isNotEmpty) 'aliases': aliases,
    if (summary.isNotEmpty) 'summary': summary,
    if (tags.isNotEmpty) 'tags': tags,
  };

  Map<String, dynamic> toCheckpointJson() => <String, dynamic>{
    'key': key,
    'kind': kind,
    ...toDataEntry(),
  };

  static TaggedScene fromCheckpointJson(Map<String, dynamic> json) =>
      TaggedScene(
        key: (json['key'] as String? ?? '').trim().toLowerCase(),
        kind: (json['kind'] as String? ?? '').trim().toLowerCase(),
        label: (json['label'] as String? ?? '').trim(),
        category: (json['category'] as String? ?? '').trim(),
        aliases: _cleanStringList(json['aliases'], maxCount: 6),
        summary: (json['summary'] as String? ?? '').trim(),
        tags: _cleanStringList(json['tags'], maxCount: 8),
      );
}

/// 单个场景/CG 待打标任务。
class SceneTask {
  const SceneTask({
    required this.key,
    required this.kind,
    required this.scriptCount,
    required this.stories,
    required this.existingLabel,
    required this.existingCategory,
    required this.existingAliases,
    required this.existingSummary,
    required this.existingTags,
  });

  final String key;
  final String kind; // 'background' | 'cg'
  final int scriptCount;
  final List<String> stories;
  final String existingLabel;
  final String existingCategory;
  final List<String> existingAliases;
  final String existingSummary;
  final List<String> existingTags;

  bool get alreadyTagged =>
      existingSummary.isNotEmpty && existingTags.isNotEmpty;
}

/// 角色立绘单个唯一视觉差分。
class ExpressionVariantSpec {
  const ExpressionVariantSpec({
    required this.canonicalSuffix,
    required this.allSuffixes,
    required this.bodyIndex,
    required this.alias,
    required this.bodyUri,
    this.faceUri,
    this.faceRect,
  });

  final String canonicalSuffix;
  final List<String> allSuffixes;
  final int bodyIndex;
  final String alias;
  final Uri bodyUri;
  final Uri? faceUri;
  final ({int x, int y, int w, int h})? faceRect;
}

class ExpressionBaseTask {
  const ExpressionBaseTask({
    required this.baseKey,
    required this.characterName,
    required this.personId,
    required this.scriptCount,
    required this.stories,
    required this.variants,
  });

  final String baseKey;
  final String characterName;
  final String personId;
  final int scriptCount;
  final List<String> stories;
  final List<ExpressionVariantSpec> variants;
}

class TokenUsageTracker {
  int requests = 0;
  int promptTokens = 0;
  int completionTokens = 0;
  int totalTokens = 0;
  int failedItems = 0;

  void add(Map<String, dynamic>? usage) {
    requests++;
    if (usage == null) return;
    final p = (usage['prompt_tokens'] as num?)?.toInt() ?? 0;
    final c = (usage['completion_tokens'] as num?)?.toInt() ?? 0;
    final t = (usage['total_tokens'] as num?)?.toInt() ?? (p + c);
    promptTokens += p;
    completionTokens += c;
    totalTokens += t;
  }
}

/// 从可能包含 Markdown 代码块或前后说明文本的模型输出中提取 JSON。
Object? extractJsonPayload(String rawText) {
  var text = rawText.trim();
  if (text.isEmpty) {
    throw const FormatException('模型返回内容为空');
  }
  final fence = RegExp(
    r'```(?:json)?\s*([\s\S]*?)```',
    caseSensitive: false,
  ).firstMatch(text);
  if (fence != null) {
    text = fence.group(1)!.trim();
  }
  try {
    return jsonDecode(text);
  } on FormatException {
    // 回退截取最外层 {...} 或 [...]
    final firstObj = text.indexOf('{');
    final lastObj = text.lastIndexOf('}');
    final firstArr = text.indexOf('[');
    final lastArr = text.lastIndexOf(']');
    String? candidate;
    if (firstObj >= 0 && lastObj > firstObj) {
      if (firstArr < 0 || firstObj < firstArr) {
        candidate = text.substring(firstObj, lastObj + 1);
      }
    }
    if (candidate == null && firstArr >= 0 && lastArr > firstArr) {
      candidate = text.substring(firstArr, lastArr + 1);
    }
    if (candidate != null) {
      return jsonDecode(candidate);
    }
    rethrow;
  }
}

List<String> _cleanStringList(
  Object? raw, {
  required int maxCount,
  Set<String> exclude = const {},
}) {
  if (raw is! List) return const [];
  final out = <String>[];
  final seen = <String>{...exclude.map((e) => e.toLowerCase())};
  for (final item in raw) {
    if (item is! String) continue;
    final trimmed = item.trim();
    if (trimmed.isEmpty || trimmed.length > 24) continue;
    final lower = trimmed.toLowerCase();
    if (seen.add(lower)) {
      out.add(trimmed);
      if (out.length >= maxCount) break;
    }
  }
  return out;
}

/// 规范化模型返回的场景/CG 打标对象，保证受控分类与已有手工字段不被意外破坏。
TaggedScene? normalizeTaggedScene({
  required SceneTask task,
  required Map<String, dynamic> raw,
  required bool overwriteCurated,
}) {
  final allowed = task.kind == 'cg' ? kCgCategories : kBackgroundCategories;
  final rawLabel = (raw['label'] as String? ?? '').trim();
  final rawCategory = (raw['category'] as String? ?? '').trim();
  final rawSummary = (raw['summary'] as String? ?? '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  var label = (!overwriteCurated && task.existingLabel.isNotEmpty)
      ? task.existingLabel
      : rawLabel;
  if (label.length > 20) {
    label = label.substring(0, 20);
  }

  var category = allowed.contains(rawCategory) ? rawCategory : '';
  if (!overwriteCurated &&
      task.existingCategory.isNotEmpty &&
      task.existingCategory != '其他' &&
      allowed.contains(task.existingCategory)) {
    category = task.existingCategory;
  }
  if (category.isEmpty) {
    category = allowed.contains(task.existingCategory)
        ? task.existingCategory
        : '其他';
  }

  var summary = rawSummary;
  if (summary.length > 80) {
    summary = '${summary.substring(0, 79)}…';
  }

  final tags = _cleanStringList(raw['tags'], maxCount: 8);
  final aliases = _cleanStringList(
    [...task.existingAliases, ...(raw['aliases'] as List? ?? const [])],
    maxCount: 6,
    exclude: {if (label.isNotEmpty) label},
  );

  if (label.isEmpty && summary.isEmpty && tags.isEmpty) {
    return null;
  }
  return TaggedScene(
    key: task.key,
    kind: task.kind,
    label: label,
    category: category,
    aliases: aliases,
    summary: summary,
    tags: tags,
  );
}

/// 规范化表情差分标签：清理标点并控制在简短直观的中文词组内。
String normalizeExpressionLabel(String raw) {
  var s = raw.trim();
  s = s.replaceAll(RegExp(r'^[#\[【(（\]】)）\d\s.\-：:]+'), '');
  s = s.replaceAll(RegExp(r'[\]】)）\s。，,;；]+$'), '');
  if (s.length > 12) {
    s = s.substring(0, 12);
  }
  return s.trim();
}

/// 解析场景/CG 批处理响应，返回 `key -> TaggedScene` 映射。
Map<String, TaggedScene> parseSceneBatchResponse({
  required String rawContent,
  required List<SceneTask> batch,
  required bool overwriteCurated,
}) {
  final payload = extractJsonPayload(rawContent);
  final rawItems = <Map<String, dynamic>>[];
  if (payload is List) {
    for (final e in payload) {
      if (e is Map<String, dynamic>) rawItems.add(e);
    }
  } else if (payload is Map<String, dynamic>) {
    final items = payload['items'];
    if (items is List) {
      for (final e in items) {
        if (e is Map<String, dynamic>) rawItems.add(e);
      }
    } else {
      rawItems.add(payload);
    }
  }

  final byKey = {for (final t in batch) t.key.toLowerCase(): t};
  final byIndex = {for (var i = 0; i < batch.length; i++) i + 1: batch[i]};
  final results = <String, TaggedScene>{};

  for (final item in rawItems) {
    SceneTask? task;
    final k = (item['key'] as String? ?? '').trim().toLowerCase();
    if (k.isNotEmpty && byKey.containsKey(k)) {
      task = byKey[k];
    } else if (item['index'] is num) {
      task = byIndex[(item['index'] as num).toInt()];
    }
    if (task == null) continue;
    final normalized = normalizeTaggedScene(
      task: task,
      raw: item,
      overwriteCurated: overwriteCurated,
    );
    if (normalized != null) {
      results[task.key] = normalized;
    }
  }
  return results;
}

/// 解析角色表情网格响应，返回 `index(1-based) -> label`。
Map<int, String> parseExpressionGridResponse({
  required String rawContent,
  required int cellCount,
}) {
  final payload = extractJsonPayload(rawContent);
  final out = <int, String>{};

  void record(int idx, Object? val) {
    if (idx < 1 || idx > cellCount || val is! String) return;
    final label = normalizeExpressionLabel(val);
    if (label.isNotEmpty) out[idx] = label;
  }

  if (payload is Map<String, dynamic>) {
    final items = payload['items'] ?? payload['expressions'];
    if (items is List) {
      for (final item in items) {
        if (item is! Map) continue;
        final idx = (item['index'] as num?)?.toInt() ??
            int.tryParse((item['index'] ?? '').toString());
        if (idx != null) {
          record(idx, item['label'] ?? item['expression']);
        }
      }
    } else if (items is Map) {
      for (final entry in items.entries) {
        final idx = int.tryParse(entry.key.toString().replaceAll('#', ''));
        if (idx != null) record(idx, entry.value);
      }
    } else {
      for (final entry in payload.entries) {
        final idx = int.tryParse(entry.key.toString().replaceAll('#', ''));
        if (idx != null) record(idx, entry.value);
      }
    }
  } else if (payload is List) {
    for (final item in payload) {
      if (item is! Map) continue;
      final idx = (item['index'] as num?)?.toInt() ??
          int.tryParse((item['index'] ?? '').toString());
      if (idx != null) {
        record(idx, item['label'] ?? item['expression']);
      }
    }
  }
  return out;
}

class _ImageFetcher {
  _ImageFetcher(this.client, this.cacheDir);

  final http.Client client;
  final Directory cacheDir;
  final Map<String, Future<Uint8List?>> _inflight = {};

  Future<Uint8List?> fetchBytes(Uri uri) {
    final key = uri.toString();
    return _inflight.putIfAbsent(key, () => _fetchUncached(uri));
  }

  Future<Uint8List?> _fetchUncached(Uri uri) async {
    final hash = sha256.convert(utf8.encode(uri.toString())).toString();
    final cacheFile = File(
      '${cacheDir.path}/${hash.substring(0, 2)}/$hash.bin',
    );
    if (await cacheFile.exists()) {
      final bytes = await cacheFile.readAsBytes();
      if (bytes.isNotEmpty) return bytes;
    }
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final resp = await client
            .get(uri, headers: {'User-Agent': 'ArkArchive-MaterialTagger/1.0'})
            .timeout(const Duration(seconds: 30));
        if (resp.statusCode == 404) return null;
        if (resp.statusCode != 200) {
          throw HttpException('HTTP ${resp.statusCode}', uri: uri);
        }
        await cacheFile.parent.create(recursive: true);
        await cacheFile.writeAsBytes(resp.bodyBytes, flush: true);
        return resp.bodyBytes;
      } on Object {
        if (attempt == 2) return null;
        await Future<void>.delayed(Duration(milliseconds: 400 * (attempt + 1)));
      }
    }
    return null;
  }
}

/// 将任意解码图像缩放并压平透明通道后编码为 JPEG。
Uint8List encodeSceneJpeg(
  img.Image decoded, {
  required int maxEdge,
  required int quality,
}) {
  final w = decoded.width;
  final h = decoded.height;
  var resized = decoded;
  if (w > maxEdge || h > maxEdge) {
    if (w >= h) {
      resized = img.copyResize(
        decoded,
        width: maxEdge,
        interpolation: img.Interpolation.average,
      );
    } else {
      resized = img.copyResize(
        decoded,
        height: maxEdge,
        interpolation: img.Interpolation.average,
      );
    }
  }
  final flat = img.Image(width: resized.width, height: resized.height);
  img.fill(flat, color: img.ColorRgb8(18, 20, 24));
  img.compositeImage(flat, resized);
  return Uint8List.fromList(img.encodeJpg(flat, quality: quality));
}

/// 裁剪单个立绘差分的面部/上半身特写，供表情对比网格使用。
img.Image cropExpressionPortrait({
  required img.Image body,
  img.Image? face,
  ({int x, int y, int w, int h})? faceRect,
  int cellSize = 320,
}) {
  final composed = img.Image(width: body.width, height: body.height);
  // 使用浅中灰底色，保证深色头发与浅色服饰/白发都清晰可见。
  img.fill(composed, color: img.ColorRgb8(226, 230, 236));
  img.compositeImage(composed, body);
  if (face != null && faceRect != null && faceRect.w > 0 && faceRect.h > 0) {
    img.compositeImage(
      composed,
      face,
      dstX: faceRect.x,
      dstY: faceRect.y,
      dstW: faceRect.w,
      dstH: faceRect.h,
    );
  }

  int cropX;
  int cropY;
  int cropW;
  int cropH;

  if (faceRect != null && faceRect.w > 0 && faceRect.h > 0) {
    final cx = faceRect.x + faceRect.w / 2.0;
    final cy = faceRect.y + faceRect.h / 2.0;
    // 紧贴面部（约 1.65 倍 faceRect），确保眉眼、嘴型、红晕与眼周阴影清晰可辨。
    final side = math.max(faceRect.w, faceRect.h) * 1.65;
    final clampedSide = side.clamp(
      64.0,
      math.min(body.width, body.height).toDouble(),
    );
    cropW = clampedSide.round();
    cropH = clampedSide.round();
    cropX = (cx - cropW / 2.0).round().clamp(0, math.max(0, body.width - cropW));
    cropY = (cy - cropH * 0.48)
        .round()
        .clamp(0, math.max(0, body.height - cropH));
  } else {
    // 非 face_overlay 立绘：找非透明区域边界，取头部面部特写区域。
    var minX = body.width;
    var minY = body.height;
    var maxX = 0;
    var maxY = 0;
    for (var y = 0; y < body.height; y += 4) {
      for (var x = 0; x < body.width; x += 4) {
        if (body.getPixel(x, y).a > 16) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    if (maxX <= minX || maxY <= minY) {
      minX = 0;
      minY = 0;
      maxX = body.width - 1;
      maxY = body.height - 1;
    }
    final contentW = maxX - minX + 1;
    final contentH = maxY - minY + 1;
    final side = math.min(
      math.max(contentW * 0.48, contentH * 0.36),
      math.min(body.width, body.height).toDouble(),
    );
    cropW = side.round().clamp(64, body.width);
    cropH = side.round().clamp(64, body.height);
    final cx = (minX + maxX) / 2.0;
    cropX = (cx - cropW / 2.0).round().clamp(0, math.max(0, body.width - cropW));
    cropY = (minY + contentH * 0.06)
        .round()
        .clamp(0, math.max(0, body.height - cropH));
  }

  final cropped = img.copyCrop(
    composed,
    x: cropX,
    y: cropY,
    width: cropW,
    height: cropH,
  );
  return img.copyResize(
    cropped,
    width: cellSize,
    height: cellSize,
    interpolation: img.Interpolation.average,
  );
}

/// 将多张人物特写拼装成带清晰编号角标 `[1]..[N]` 的对比网格 JPEG。
Uint8List buildExpressionContactSheet(
  List<img.Image> cells, {
  int cellSize = 320,
  int quality = 86,
}) {
  final count = cells.length;
  final cols = count <= 9
      ? math.min(3, math.max(1, math.sqrt(count).ceil()))
      : math.min(4, math.max(1, math.sqrt(count).ceil()));
  final rows = (count / cols).ceil();
  const gap = 6;
  final width = cols * cellSize + (cols + 1) * gap;
  final height = rows * cellSize + (rows + 1) * gap;

  final sheet = img.Image(width: width, height: height);
  img.fill(sheet, color: img.ColorRgb8(36, 40, 48));

  for (var i = 0; i < count; i++) {
    final col = i % cols;
    final row = i ~/ cols;
    final x = gap + col * (cellSize + gap);
    final y = gap + row * (cellSize + gap);
    img.compositeImage(sheet, cells[i], dstX: x, dstY: y);

    final tag = '${i + 1}';
    final badgeW = tag.length == 1 ? 36 : 48;
    img.fillRect(
      sheet,
      x1: x + 4,
      y1: y + 4,
      x2: x + 4 + badgeW,
      y2: y + 36,
      color: img.ColorRgba8(18, 22, 28, 220),
    );
    img.drawString(
      sheet,
      tag,
      font: img.arial24,
      x: x + 12,
      y: y + 8,
      color: img.ColorRgb8(255, 224, 96),
    );
  }
  return Uint8List.fromList(img.encodeJpg(sheet, quality: quality));
}

class _VisionClient {
  _VisionClient(this.config, this.httpClient, this.usage);

  final TaggerConfig config;
  final http.Client httpClient;
  final TokenUsageTracker usage;

  Future<String> chat({
    required String systemPrompt,
    required List<Map<String, dynamic>> userContent,
  }) async {
    final uri = config.resolveChatCompletionsUri();
    final bodyMap = <String, dynamic>{
      'model': config.modelId,
      'temperature': 0.2,
      if (config.reasoningEffort.isNotEmpty)
        'reasoning_effort': config.reasoningEffort,
      'messages': [
        {'role': 'system', 'content': systemPrompt},
        {'role': 'user', 'content': userContent},
      ],
    };
    final bodyJson = jsonEncode(bodyMap);

    Object? lastError;
    for (var attempt = 0; attempt < config.maxRetries; attempt++) {
      try {
        final resp = await httpClient
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer ${config.apiKey}',
              },
              body: bodyJson,
            )
            .timeout(Duration(seconds: config.timeoutSeconds));

        if (resp.statusCode == 401 || resp.statusCode == 403) {
          throw HttpException(
            '鉴权失败（HTTP ${resp.statusCode}），请检查 apiKey 与 baseUrl。',
            uri: uri,
          );
        }
        if (resp.statusCode == 429 || resp.statusCode >= 500) {
          throw HttpException(
            '服务端限流或临时错误（HTTP ${resp.statusCode}）：${_truncate(resp.body, 200)}',
            uri: uri,
          );
        }
        if (resp.statusCode != 200) {
          throw HttpException(
            'HTTP ${resp.statusCode}：${_truncate(resp.body, 300)}',
            uri: uri,
          );
        }

        final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('API 返回非 JSON 对象');
        }
        usage.add(decoded['usage'] as Map<String, dynamic>?);
        final choices = decoded['choices'] as List?;
        if (choices == null || choices.isEmpty) {
          throw const FormatException('API 返回缺少 choices');
        }
        final message = (choices.first as Map)['message'] as Map?;
        final content = message?['content'];
        if (content is String) return content;
        if (content is List) {
          return content
              .whereType<Map>()
              .where((p) => p['type'] == 'text' && p['text'] is String)
              .map((p) => p['text'] as String)
              .join('\n');
        }
        throw const FormatException('API message.content 格式无效');
      } on Object catch (error) {
        lastError = error;
        final isAuth = error.toString().contains('鉴权失败');
        if (isAuth || attempt == config.maxRetries - 1) rethrow;
        await Future<void>.delayed(
          Duration(milliseconds: 1200 * (attempt + 1)),
        );
      }
    }
    throw StateError('模型调用失败：$lastError');
  }
}

String _truncate(String s, int maxLen) =>
    s.length <= maxLen ? s : '${s.substring(0, maxLen)}…';

Uri _sceneUri(String key, {required bool cg}) {
  final dir = cg ? 'images' : 'background';
  return _assetBaseUri.resolve('avg/$dir/${key.toLowerCase()}.png');
}

Uri _characterUri(String path) => _assetBaseUri.resolve(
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

List<ExpressionVariantSpec> _extractUniqueVariants(
  String rawBaseKey,
  Map<String, dynamic> charData,
) {
  final rows = (charData['array'] as List? ?? const [])
      .whereType<Map>()
      .map((e) => e.cast<String, dynamic>())
      .toList();
  final groups = charData['groups'] as List? ?? const [];

  final bySig = <String, _MutableVariant>{};
  for (var i = 0; i < rows.length; i++) {
    final raw = rows[i];
    final number = (raw['index'] as num?)?.toInt() ?? i;
    final bodyIdx = (raw['body'] as num?)?.toInt() ?? 0;
    final num1 = number + 1;
    final body1 = bodyIdx + 1;
    final suffix = '#$num1${body1 > 1 ? '\$$body1' : ''}';
    final alias = (raw['alias'] as String? ?? '').trim();

    final group = (raw['group'] as num?)?.toInt() ?? -1;
    Uri? bodyUri;
    Uri? faceUri;
    ({int x, int y, int w, int h})? faceRect;

    if (group < 0) {
      final imagePath = raw['image'];
      if (imagePath is String && imagePath.isNotEmpty) {
        bodyUri = _characterUri(imagePath);
      } else if (raw['name'] is String && (raw['name'] as String).isNotEmpty) {
        bodyUri = _cutinUri(raw['name'] as String);
      }
    } else if (group < groups.length && groups[group] is Map) {
      final cfg = groups[group] as Map;
      if (cfg['mode'] == 'face_overlay' &&
          cfg['base'] is String &&
          raw['face'] is String) {
        bodyUri = _characterUri(cfg['base'] as String);
        faceUri = _characterUri(raw['face'] as String);
        final rect = cfg['faceRect'] as Map?;
        if (rect != null) {
          faceRect = (
            x: (rect['x'] as num?)?.round() ?? 0,
            y: (rect['y'] as num?)?.round() ?? 0,
            w: (rect['w'] as num?)?.round() ?? 0,
            h: (rect['h'] as num?)?.round() ?? 0,
          );
        }
      }
    }
    if (bodyUri == null) continue;
    final sig = '$bodyUri|${faceUri ?? ''}|${faceRect ?? ''}';
    final existing = bySig[sig];
    if (existing != null) {
      existing.allSuffixes.add(suffix);
    } else {
      bySig[sig] = _MutableVariant(
        canonicalSuffix: suffix,
        allSuffixes: [suffix],
        bodyIndex: body1,
        alias: alias,
        bodyUri: bodyUri,
        faceUri: faceUri,
        faceRect: faceRect,
      );
    }
  }
  return [
    for (final v in bySig.values)
      ExpressionVariantSpec(
        canonicalSuffix: v.canonicalSuffix,
        allSuffixes: List.unmodifiable(v.allSuffixes),
        bodyIndex: v.bodyIndex,
        alias: v.alias,
        bodyUri: v.bodyUri,
        faceUri: v.faceUri,
        faceRect: v.faceRect,
      ),
  ];
}

class _MutableVariant {
  _MutableVariant({
    required this.canonicalSuffix,
    required this.allSuffixes,
    required this.bodyIndex,
    required this.alias,
    required this.bodyUri,
    this.faceUri,
    this.faceRect,
  });

  final String canonicalSuffix;
  final List<String> allSuffixes;
  final int bodyIndex;
  final String alias;
  final Uri bodyUri;
  final Uri? faceUri;
  final ({int x, int y, int w, int h})? faceRect;
}

List<SceneTask> _pickPilotScenes(List<SceneTask> all, int limit) {
  if (all.length <= limit) return all;
  final picked = <SceneTask>[];
  final seen = <String>{};
  void add(SceneTask? t) {
    if (t == null || !seen.add(t.key)) return;
    picked.add(t);
  }

  // 优先纳入已有手工 label 的代表条目（验证是否保留原 label 且补齐 summary/tags）。
  for (final t in all) {
    if (t.existingLabel.isNotEmpty) {
      add(t);
      if (picked.length >= 2) break;
    }
  }

  // 按现有分类轮询抽取高频与中频样本，覆盖多类场景。
  final byCat = <String, List<SceneTask>>{};
  for (final t in all) {
    byCat.putIfAbsent(t.existingCategory, () => []).add(t);
  }
  for (final list in byCat.values) {
    list.sort((a, b) => b.scriptCount.compareTo(a.scriptCount));
  }
  final cats = byCat.keys.toList()..sort();
  var round = 0;
  while (picked.length < limit) {
    var progressed = false;
    for (final cat in cats) {
      final list = byCat[cat]!;
      if (list.isEmpty) continue;
      // 交替抽头部与中段样本，既测高频又测长尾。
      final idx = round.isEven
          ? (round ~/ 2)
          : math.min(list.length - 1, list.length ~/ 2 + (round ~/ 2));
      if (idx < list.length) {
        add(list[idx]);
        progressed = true;
        if (picked.length >= limit) break;
      }
    }
    if (!progressed) break;
    round++;
  }
  return picked.take(limit).toList();
}

List<ExpressionBaseTask> _pickPilotExpressions(
  List<ExpressionBaseTask> all,
  int limit,
) {
  if (all.length <= limit) return all;
  final picked = <ExpressionBaseTask>[];
  final seen = <String>{};
  void add(ExpressionBaseTask? t) {
    if (t == null || !seen.add(t.baseKey)) return;
    picked.add(t);
  }

  // 优先挑出高辨识度代表：凯尔希（face_overlay）、阿米娅、煌（多 body）、单图旧立绘等。
  for (final preferred in [
    'avg_003_kalts_1',
    'avg_002_amiya_1',
    'avg_017_huang_1',
    'char_003_kalts_1',
  ]) {
    for (final t in all) {
      if (t.baseKey == preferred) {
        add(t);
        break;
      }
    }
  }
  // 再按出场数降序补足，包含至少 1 个非 face_overlay 和 1 个中频角色。
  final singleMode = all.where(
    (t) => t.variants.every((v) => v.faceUri == null),
  );
  if (singleMode.isNotEmpty) add(singleMode.first);
  for (final t in all) {
    if (picked.length >= limit) break;
    add(t);
  }
  return picked.take(limit).toList();
}

const _sceneSystemPrompt = '''你是《明日方舟》剧情编辑器的资深视觉资产编目员。请根据提供的实际画面，为每张图生成精准、客观、便于检索的中文元数据。

严格要求：
1. 只描述图片中真实可见的视觉内容，禁止脑补剧情台词、未出现的人物或故事设定。
2. 仅输出一个合法 JSON 对象，格式为 {"items": [...]}，不要附加任何解释或 Markdown 之外的文字。
3. 每条对象必须包含字段：
   - "key": 原样返回输入的资源键
   - "label": 4–12 字精准中文场景/画面名（具体且有区分度；若输入已有 existingLabel，请直接沿用 existingLabel）
   - "category": 必须严格从给定允许分类列表中选 1 个
   - "summary": 20–45 字一句话客观画面描述，写清主体、构图/景别、光线色调与氛围
   - "tags": 4–8 个简洁中文结构化标签数组，优先覆盖以下维度：
     * 时段：白天 / 黄昏 / 夜晚 / 黎明 / 室内光（不适用可省）
     * 天气光效：晴朗 / 阴天 / 雨天 / 雪天 / 雾气 / 火焰 / 警报红光 / 蓝光 / 逆光 / 霓虹 / 暗光 / 强光
     * 空间地点：室内 / 室外 / 天台 / 走廊 / 街道 / 实验室 / 办公室 / 病房 / 大厅 / 基地 / 舰桥 / 巷道 / 广场 / 森林 / 荒野 / 雪原 / 海岸 / 废墟 / 战场 / 地下 / 天空 等具体词
     * 色调氛围：冷色调 / 暖色调 / 压抑 / 紧张 / 肃穆 / 温馨 / 荒凉 / 神秘 / 希望 / 日常 / 史诗
     * 若为 CG，补充主体构图标签：单人 / 双人 / 群像 / 背影 / 对峙 / 战斗 / 拥抱 / 受伤 / 器物 / 晶体 / 建筑 / 特写 / 远景 等
   - "aliases": 3–6 个实用检索同义词或短语（与 label 不重复）''';

const _expressionSystemPrompt = '''你是《明日方舟》剧情编辑器的立绘差分标注员。你会看到同一角色在同套立绘下的多张编号面部特写网格图（每格左上角标有黄色数字编号 1, 2, 3...）。

请逐格独立观察并横向对比，重点核对四项真实可见特征：
1. 眉形：平直 / 挑眉 / 紧皱 / 八字下垂（担忧或忧伤）
2. 眼部：正常睁眼 / 闭眼 / 眯眼 / 睁大惊讶 / 单眼眨眼 / 含泪流泪 / 眼神锐利或冷峻
3. 嘴型：闭嘴 / 微微微笑 / 露齿笑 / 小幅张口说话 / 大幅张口惊呼或怒吼 / 咬牙 / 嘴角下撇
4. 面部特效：仅在与常规格（如格 1）对比时**明显新增**大面积颊红/羞赧斜线才标「脸红/害羞」；明显出现额头或眼周大块暗沉阴影才标「阴沉/黑脸」；切勿把角色固有肤色阴影误判为脸红，也禁止把上一格的情绪惯性延续到下一格！

严格要求：
1. 仅输出一个合法 JSON 对象，格式为 {"items": [{"index": 1, "label": "..."}, ...]}，必须覆盖输入列出的全部编号。
2. 每个 "label" 控制在 2–6 个中文字，直白准确。参考词例：平静、平静开口、微笑、温和微笑、露齿大笑、眨眼笑、闭眼、闭眼微笑、闭眼皱眉、皱眉严肃、凝重、冷峻、愤怒、阴沉怒吼、咬牙切齿、惊讶、惊恐、担忧、忧伤、含泪哭泣、无奈苦笑、害羞脸红、思考疑惑、阴沉黑脸、侧目警惕、疲惫。
3. 若两格几乎相同但一个闭嘴一个张嘴，明确区分（如「平静」与「平静开口」、「严肃」与「严肃开口」）。
4. 禁止输出编号、标点或解释性长句。''';

Future<void> _parallelFor<T>(
  List<T> items,
  int concurrency,
  Future<void> Function(T) action,
) async {
  var next = 0;
  await Future.wait([
    for (var w = 0; w < concurrency; w++)
      () async {
        while (next < items.length) {
          final item = items[next++];
          await action(item);
        }
      }(),
  ]);
}

Future<void> _writeAtomically(File target, String content) async {
  await target.parent.create(recursive: true);
  final tmp = File('${target.path}.tmp.$pid');
  await tmp.writeAsString(content, flush: true);
  await tmp.rename(target.path);
}

Map<String, TaggedScene> _loadSceneCheckpoint(File file) {
  final map = <String, TaggedScene>{};
  if (!file.existsSync()) return map;
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    try {
      final decoded = jsonDecode(trimmed) as Map<String, dynamic>;
      final item = TaggedScene.fromCheckpointJson(decoded);
      if (item.key.isNotEmpty) map[item.key] = item;
    } catch (_) {}
  }
  return map;
}

Map<String, Map<String, String>> _loadExpressionCheckpoint(File file) {
  final map = <String, Map<String, String>>{};
  if (!file.existsSync()) return map;
  for (final line in file.readAsLinesSync()) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    try {
      final decoded = jsonDecode(trimmed) as Map<String, dynamic>;
      final baseKey = (decoded['baseKey'] as String? ?? '').trim().toLowerCase();
      final exprs = decoded['expressions'] as Map?;
      if (baseKey.isEmpty || exprs == null) continue;
      final out = <String, String>{};
      for (final e in exprs.entries) {
        final v = normalizeExpressionLabel(e.value.toString());
        if (v.isNotEmpty) out[e.key.toString()] = v;
      }
      if (out.isNotEmpty) map[baseKey] = out;
    } catch (_) {}
  }
  return map;
}

Future<void> main(List<String> args) async {
  TaggerOptions options;
  try {
    options = TaggerOptions(args);
  } on FormatException catch (e) {
    stderr.writeln('参数错误：${e.message}');
    stderr.writeln(_help);
    exitCode = 2;
    return;
  }
  if (options.help) {
    stdout.write(_help);
    return;
  }
  if (!options.pilot && !options.apply) {
    stderr.writeln('请明确指定 --pilot（小样试跑）或 --apply（写入 tool/data/）。');
    stderr.writeln(_help);
    exitCode = 2;
    return;
  }

  final config = TaggerConfig.load(
    options.configPath,
    modelOverride: options.modelOverride,
    reasoningEffortOverride: options.reasoningEffortOverride,
    concurrencyOverride: options.concurrency,
    gridSizeOverride: options.gridSize,
    scopesOverride: options.scopeOverride,
  );

  final materialIndex =
      jsonDecode(File('assets/editor/material_index.json').readAsStringSync())
          as Map<String, dynamic>;
  final mediaCatalog =
      jsonDecode(File('assets/editor/media_catalog.json').readAsStringSync())
          as Map<String, dynamic>;
  final characterIndex =
      jsonDecode(File('assets/characters/index.json').readAsStringSync())
          as Map<String, dynamic>;

  final personNames = <String, String>{};
  for (final p in (characterIndex['people'] as List? ?? const [])) {
    if (p is Map && p['id'] is String && p['name'] is String) {
      personNames[p['id'] as String] = p['name'] as String;
    }
  }

  final existingScenesRaw =
      jsonDecode(File('tool/data/editor_scenes.json').readAsStringSync())
          as Map<String, dynamic>;
  final existingBgData =
      (existingScenesRaw['backgrounds'] as Map<String, dynamic>? ?? const {});
  final existingCgData =
      (existingScenesRaw['cgs'] as Map<String, dynamic>? ?? const {});

  final exprFile = File('tool/data/editor_expressions.json');
  final existingExprData = exprFile.existsSync()
      ? (jsonDecode(exprFile.readAsStringSync()) as Map<String, dynamic>)
      : <String, dynamic>{};

  final cacheDir = Directory(options.cacheDir);
  await cacheDir.create(recursive: true);
  final checkpointDir = Directory(options.checkpointDir);
  if (options.apply) await checkpointDir.create(recursive: true);
  final pilotOutDir = Directory(options.pilotOutDir);
  if (options.pilot) {
    if (await pilotOutDir.exists()) {
      await pilotOutDir.delete(recursive: true);
    }
    await pilotOutDir.create(recursive: true);
  }

  final httpClient = http.Client();
  final fetcher = _ImageFetcher(httpClient, cacheDir);
  final usage = TokenUsageTracker();
  final vision = _VisionClient(config, httpClient, usage);
  final stopwatch = Stopwatch()..start();

  stdout.writeln(
    '[tagger] 模式=${options.pilot ? "pilot" : "apply"} | 模型=${config.modelId} '
    '| 并发=${config.concurrency} | 范围=${config.scopes.join(",")}',
  );

  final pilotReportLines = <String>[
    '# 素材离线视觉打标试跑报告',
    '',
    '- 模型：`${config.modelId}`',
    '- 参数：`sceneBatchSize=${config.sceneBatchSize}`, `imageMaxEdge=${config.imageMaxEdge}`, `expressionGridSize=${config.expressionGridSize}`, `reasoningEffort=${config.reasoningEffort.isEmpty ? "(默认)" : config.reasoningEffort}`',
    '',
  ];
  final pilotJsonOutput = <String, dynamic>{
    'modelId': config.modelId,
    'backgrounds': <String, dynamic>{},
    'cgs': <String, dynamic>{},
    'expressions': <String, dynamic>{},
  };

  try {
    // 1. 背景与 CG 打标
    for (final scope in ['backgrounds', 'cgs']) {
      if (!config.scopes.contains(scope)) continue;
      final isCg = scope == 'cgs';
      final kind = isCg ? 'cg' : 'background';
      final indexMap = materialIndex[scope] as Map<String, dynamic>? ?? const {};
      final curatedMap = isCg ? existingCgData : existingBgData;
      final ckptFile = File('${checkpointDir.path}/$scope.jsonl');
      final checkpoint = options.apply
          ? _loadSceneCheckpoint(ckptFile)
          : <String, TaggedScene>{};

      var tasks = <SceneTask>[];
      for (final entry in indexMap.entries) {
        final key = entry.key.toLowerCase();
        if (options.keyFilter.isNotEmpty && !options.keyFilter.contains(key)) {
          continue;
        }
        final idx = entry.value as Map<String, dynamic>? ?? const {};
        final cur = curatedMap[key] as Map<String, dynamic>? ?? const {};
        final task = SceneTask(
          key: key,
          kind: kind,
          scriptCount: (idx['scriptCount'] as num?)?.toInt() ?? 0,
          stories: [
            for (final s in (idx['stories'] as List? ?? const [])) s.toString(),
          ],
          existingLabel: (cur['label'] as String? ?? '').trim(),
          existingCategory: (cur['category'] as String? ?? '').trim(),
          existingAliases: _cleanStringList(cur['aliases'], maxCount: 6),
          existingSummary: (cur['summary'] as String? ?? '').trim(),
          existingTags: _cleanStringList(cur['tags'], maxCount: 8),
        );
        if (options.apply &&
            !options.force &&
            (checkpoint.containsKey(key) || task.alreadyTagged)) {
          continue;
        }
        tasks.add(task);
      }
      tasks.sort((a, b) {
        final c = b.scriptCount.compareTo(a.scriptCount);
        return c != 0 ? c : a.key.compareTo(b.key);
      });

      final targetLimit = options.limit ?? (options.pilot ? 12 : null);
      if (targetLimit != null) {
        tasks = options.pilot
            ? _pickPilotScenes(tasks, targetLimit)
            : tasks.take(targetLimit).toList();
      }

      stdout.writeln(
        '[tagger][$scope] 待处理 ${tasks.length} 条（已完成断点 ${checkpoint.length} 条）',
      );
      if (tasks.isEmpty) continue;

      final batches = <List<SceneTask>>[];
      for (var i = 0; i < tasks.length; i += config.sceneBatchSize) {
        batches.add(
          tasks.sublist(
            i,
            math.min(i + config.sceneBatchSize, tasks.length),
          ),
        );
      }

      final completedMap = SplayTreeMap<String, TaggedScene>();
      final missingImages = <String>[];
      var doneCount = 0;

      await _parallelFor(batches, config.concurrency, (batch) async {
        final ready = <(SceneTask, Uint8List)>[];
        for (final task in batch) {
          var rawBytes = await fetcher.fetchBytes(
            _sceneUri(task.key, cg: isCg),
          );
          if (rawBytes == null && isCg) {
            rawBytes = await fetcher.fetchBytes(
              _sceneUri(task.key, cg: false),
            );
          }
          if (rawBytes == null) {
            missingImages.add(task.key);
            usage.failedItems++;
            continue;
          }
          final decoded = img.decodeImage(rawBytes);
          if (decoded == null) {
            missingImages.add(task.key);
            usage.failedItems++;
            continue;
          }
          final jpeg = encodeSceneJpeg(
            decoded,
            maxEdge: config.imageMaxEdge,
            quality: config.jpegQuality,
          );
          if (options.pilot) {
            final imgFile = File(
              '${pilotOutDir.path}/images/$scope/${task.key}.jpg',
            );
            await imgFile.parent.create(recursive: true);
            await imgFile.writeAsBytes(jpeg, flush: true);
          }
          ready.add((task, jpeg));
        }
        if (ready.isEmpty) return;

        var pending = List<(SceneTask, Uint8List)>.from(ready);
        for (var round = 0; round < 2 && pending.isNotEmpty; round++) {
          final allowedList = (isCg ? kCgCategories : kBackgroundCategories)
              .join(' / ');
          final metaLines = <String>[
            '本批共 ${pending.length} 张${isCg ? "剧情插图/CG" : "场景背景图"}，允许分类：$allowedList。',
            '请按顺序逐张返回 JSON（items 数组与下列键一一对应）：',
          ];
          final content = <Map<String, dynamic>>[];
          for (var i = 0; i < pending.length; i++) {
            final (task, _) = pending[i];
            final ctx = [
              '${i + 1}. key="${task.key}"',
              if (task.existingLabel.isNotEmpty)
                'existingLabel="${task.existingLabel}"（请保留）',
              if (task.existingCategory.isNotEmpty)
                'existingCategory="${task.existingCategory}"',
              if (task.stories.isNotEmpty)
                '出场篇章=${task.stories.take(3).join("、")}',
            ].join(' | ');
            metaLines.add(ctx);
          }
          content.add({'type': 'text', 'text': metaLines.join('\n')});
          for (var i = 0; i < pending.length; i++) {
            final (task, jpeg) = pending[i];
            content.add({
              'type': 'text',
              'text': '图 ${i + 1}（key=${task.key}）：',
            });
            content.add({
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(jpeg)}',
              },
            });
          }

          try {
            final sw = Stopwatch()..start();
            final rawReply = await vision.chat(
              systemPrompt: _sceneSystemPrompt,
              userContent: content,
            );
            final parsed = parseSceneBatchResponse(
              rawContent: rawReply,
              batch: [for (final (t, _) in pending) t],
              overwriteCurated: options.overwriteCurated,
            );
            final nextPending = <(SceneTask, Uint8List)>[];
            for (final pair in pending) {
              final res = parsed[pair.$1.key];
              if (res != null) {
                completedMap[res.key] = res;
                if (options.apply) {
                  ckptFile.writeAsStringSync(
                    '${jsonEncode(res.toCheckpointJson())}\n',
                    mode: FileMode.append,
                    flush: true,
                  );
                }
              } else {
                nextPending.add(pair);
              }
            }
            doneCount += pending.length - nextPending.length;
            stdout.writeln(
              '[tagger][$scope] +${pending.length - nextPending.length} '
              '($doneCount/${tasks.length}) | ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s '
              '| cumTok=${usage.totalTokens}',
            );
            pending = nextPending;
          } on Object catch (error) {
            stderr.writeln(
              '[tagger][$scope] 批次失败（round=${round + 1}, keys=${pending.map((p) => p.$1.key).join(",")}）：$error',
            );
            if (round == 1) {
              usage.failedItems += pending.length;
            }
          }
        }
      });

      if (missingImages.isNotEmpty) {
        stdout.writeln(
          '[tagger][$scope] 图片缺失/解码失败 ${missingImages.length} 张：'
          '${missingImages.take(10).join(", ")}',
        );
      }

      if (options.pilot) {
        pilotReportLines.add('## ${isCg ? "CG 样本" : "背景样本"}（${completedMap.length}/${tasks.length}）');
        pilotReportLines.add('');
        for (final t in tasks) {
          final res = completedMap[t.key];
          if (res == null) {
            pilotReportLines.add('- ❌ `${t.key}`：未能成功打标');
            continue;
          }
          pilotJsonOutput[scope][res.key] = res.toDataEntry();
          pilotReportLines.add('### `${res.key}` — ${res.label}');
          pilotReportLines.add('');
          pilotReportLines.add(
            '- 分类：`[${res.category}]` | 原分类：`${t.existingCategory.isEmpty ? "-" : t.existingCategory}` | 原名称：`${t.existingLabel.isEmpty ? "-" : t.existingLabel}` | 出场：`${t.scriptCount}` 篇',
          );
          pilotReportLines.add('- 摘要：${res.summary}');
          pilotReportLines.add('- 标签：`${res.tags.join("`, `")}`');
          pilotReportLines.add('- 别名：`${res.aliases.join("`, `")}`');
          pilotReportLines.add(
            '- 缩略图：`images/$scope/${res.key}.jpg`',
          );
          pilotReportLines.add('');
        }
      } else if (options.apply) {
        // 合并现有 + 断点 + 本次结果并原子写回 editor_scenes.json
        final mergedScenes = SplayTreeMap<String, dynamic>.from(
          existingScenesRaw,
        );
        final bucket = SplayTreeMap<String, dynamic>();
        for (final entry in curatedMap.entries) {
          bucket[entry.key.toLowerCase()] = entry.value;
        }
        final allNew = <String, TaggedScene>{...checkpoint, ...completedMap};
        for (final entry in allNew.entries) {
          bucket[entry.key] = entry.value.toDataEntry();
        }
        mergedScenes[scope] = bucket;
        existingScenesRaw[scope] = bucket;
        final encoded =
            '${const JsonEncoder.withIndent('  ').convert(mergedScenes)}\n';
        await _writeAtomically(File('tool/data/editor_scenes.json'), encoded);
        stdout.writeln(
          '[tagger][$scope] 已写回 tool/data/editor_scenes.json（共 ${bucket.length} 条）',
        );
      }
    }

    // 2. 高频角色立绘差分打标
    if (config.scopes.contains('expressions')) {
      final charArtMap =
          materialIndex['characterArt'] as Map<String, dynamic>? ?? const {};
      final catalogChars =
          mediaCatalog['characters'] as Map<String, dynamic>? ?? const {};
      final catalogByLower = <String, MapEntry<String, Map<String, dynamic>>>{
        for (final e in catalogChars.entries)
          if (e.value is Map<String, dynamic>)
            e.key.toLowerCase(): MapEntry(
              e.key,
              e.value as Map<String, dynamic>,
            ),
      };

      // 计算 Top N 人物集合
      final byPersonCount = <String, int>{};
      for (final entry in charArtMap.entries) {
        final meta = entry.value as Map<String, dynamic>? ?? const {};
        final pid = meta['personId'] as String?;
        if (pid == null || pid.isEmpty) continue;
        byPersonCount[pid] =
            (byPersonCount[pid] ?? 0) +
            ((meta['scriptCount'] as num?)?.toInt() ?? 0);
      }
      final topPersons = (byPersonCount.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value)))
          .take(config.characterTopPersons)
          .map((e) => e.key)
          .toSet();

      final ckptFile = File('${checkpointDir.path}/expressions.jsonl');
      final checkpoint = options.apply
          ? _loadExpressionCheckpoint(ckptFile)
          : <String, Map<String, String>>{};

      var exprTasks = <ExpressionBaseTask>[];
      for (final entry in charArtMap.entries) {
        final baseKey = entry.key.toLowerCase();
        if (baseKey == 'char_empty') continue;
        if (options.keyFilter.isNotEmpty &&
            !options.keyFilter.contains(baseKey)) {
          continue;
        }
        final meta = entry.value as Map<String, dynamic>? ?? const {};
        final scriptCount = (meta['scriptCount'] as num?)?.toInt() ?? 0;
        final pid = meta['personId'] as String? ?? '';
        final qualifies = options.keyFilter.isNotEmpty ||
            scriptCount >= config.characterMinScripts ||
            (pid.isNotEmpty && topPersons.contains(pid));
        if (!qualifies) continue;

        final catEntry = catalogByLower[baseKey];
        if (catEntry == null) continue;
        final variants = _extractUniqueVariants(catEntry.key, catEntry.value);
        if (variants.length <= 1) continue;

        if (options.apply &&
            !options.force &&
            (checkpoint.containsKey(baseKey) ||
                existingExprData.containsKey(baseKey))) {
          continue;
        }

        exprTasks.add(
          ExpressionBaseTask(
            baseKey: baseKey,
            characterName: personNames[pid] ?? baseKey,
            personId: pid,
            scriptCount: scriptCount,
            stories: [
              for (final s in (meta['stories'] as List? ?? const []))
                s.toString(),
            ],
            variants: variants,
          ),
        );
      }

      exprTasks.sort((a, b) {
        final c = b.scriptCount.compareTo(a.scriptCount);
        return c != 0 ? c : a.baseKey.compareTo(b.baseKey);
      });

      final targetLimit = options.limit ?? (options.pilot ? 6 : null);
      if (targetLimit != null) {
        exprTasks = options.pilot
            ? _pickPilotExpressions(exprTasks, targetLimit)
            : exprTasks.take(targetLimit).toList();
      }

      stdout.writeln(
        '[tagger][expressions] 待处理 ${exprTasks.length} 组立绘'
        '（共 ${exprTasks.fold<int>(0, (s, t) => s + t.variants.length)} 个唯一差分，'
        '已完成断点 ${checkpoint.length} 组）',
      );

      final completedExpr = SplayTreeMap<String, Map<String, String>>();
      final pilotSheetPaths = <String, List<String>>{};
      var doneBases = 0;

      await _parallelFor(exprTasks, config.concurrency, (task) async {
        // 按 bodyIndex 分组，避免不同身体/服装跨组混在一起导致对比失焦。
        final byBody = SplayTreeMap<int, List<ExpressionVariantSpec>>();
        for (final v in task.variants) {
          byBody.putIfAbsent(v.bodyIndex, () => []).add(v);
        }

        final decodedBodies = <String, img.Image>{};
        final exprResult = SplayTreeMap<String, String>();
        final sheetsForTask = <String>[];

        for (final bodyGroup in byBody.entries) {
          final variants = bodyGroup.value;
          for (var start = 0;
              start < variants.length;
              start += config.expressionGridSize) {
            final chunk = variants.sublist(
              start,
              math.min(start + config.expressionGridSize, variants.length),
            );
            final cells = <img.Image>[];
            final cellSpecs = <ExpressionVariantSpec>[];

            for (final spec in chunk) {
              final bodyKey = spec.bodyUri.toString();
              var bodyImg = decodedBodies[bodyKey];
              if (bodyImg == null) {
                final bytes = await fetcher.fetchBytes(spec.bodyUri);
                if (bytes != null) {
                  bodyImg = img.decodeImage(bytes);
                  if (bodyImg != null) decodedBodies[bodyKey] = bodyImg;
                }
              }
              if (bodyImg == null) continue;

              img.Image? faceImg;
              if (spec.faceUri != null) {
                final fBytes = await fetcher.fetchBytes(spec.faceUri!);
                if (fBytes != null) faceImg = img.decodeImage(fBytes);
              }
              cells.add(
                cropExpressionPortrait(
                  body: bodyImg,
                  face: faceImg,
                  faceRect: spec.faceRect,
                ),
              );
              cellSpecs.add(spec);
            }
            if (cells.isEmpty) continue;

            final sheetJpeg = buildExpressionContactSheet(cells);
            final sheetName =
                '${task.baseKey}_b${bodyGroup.key}_p${start ~/ config.expressionGridSize + 1}.jpg';
            if (options.pilot) {
              final sheetFile = File(
                '${pilotOutDir.path}/images/expressions/$sheetName',
              );
              await sheetFile.parent.create(recursive: true);
              await sheetFile.writeAsBytes(sheetJpeg, flush: true);
              sheetsForTask.add('images/expressions/$sheetName');
            }

            final mappingText = [
              '角色：${task.characterName}（baseKey=${task.baseKey}，形象体 \$${bodyGroup.key}）',
              '网格中共有 ${cellSpecs.length} 个带编号特写，请逐一对比并标注每个编号的表情/神态标签：',
              for (var i = 0; i < cellSpecs.length; i++)
                '${i + 1}: 差分键 ${cellSpecs[i].canonicalSuffix}'
                '${cellSpecs[i].alias.isNotEmpty ? "（原别名：${cellSpecs[i].alias}）" : ""}',
            ].join('\n');

            try {
              final sw = Stopwatch()..start();
              final rawReply = await vision.chat(
                systemPrompt: _expressionSystemPrompt,
                userContent: [
                  {'type': 'text', 'text': mappingText},
                  {
                    'type': 'image_url',
                    'image_url': {
                      'url': 'data:image/jpeg;base64,${base64Encode(sheetJpeg)}',
                    },
                  },
                ],
              );
              final parsed = parseExpressionGridResponse(
                rawContent: rawReply,
                cellCount: cellSpecs.length,
              );
              for (var i = 0; i < cellSpecs.length; i++) {
                final label = parsed[i + 1];
                if (label == null || label.isEmpty) continue;
                for (final suf in cellSpecs[i].allSuffixes) {
                  exprResult[suf] = label;
                }
              }
              stdout.writeln(
                '[tagger][expressions] ${task.baseKey} (\$${bodyGroup.key}) '
                '${parsed.length}/${cellSpecs.length} 格 | '
                '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s | cumTok=${usage.totalTokens}',
              );
            } on Object catch (error) {
              stderr.writeln(
                '[tagger][expressions] ${task.baseKey} (\$${bodyGroup.key}) 失败：$error',
              );
              usage.failedItems += cellSpecs.length;
            }
          }
        }

        if (exprResult.isNotEmpty) {
          completedExpr[task.baseKey] = exprResult;
          pilotSheetPaths[task.baseKey] = sheetsForTask;
          if (options.apply) {
            ckptFile.writeAsStringSync(
              '${jsonEncode({"baseKey": task.baseKey, "expressions": exprResult})}\n',
              mode: FileMode.append,
              flush: true,
            );
          }
        }
        doneBases++;
        stdout.writeln(
          '[tagger][expressions] 进度 $doneBases/${exprTasks.length}（${task.baseKey}）',
        );
      });

      if (options.pilot) {
        pilotReportLines.add(
          '## 高频角色立绘差分样本（${completedExpr.length}/${exprTasks.length} 组）',
        );
        pilotReportLines.add('');
        for (final t in exprTasks) {
          final res = completedExpr[t.baseKey];
          if (res == null) {
            pilotReportLines.add('- ❌ `${t.baseKey}`（${t.characterName}）：未能成功打标');
            continue;
          }
          pilotJsonOutput['expressions'][t.baseKey] = res;
          pilotReportLines.add(
            '### `${t.baseKey}` — ${t.characterName}（出场 ${t.scriptCount} 篇，${res.length} 个差分）',
          );
          pilotReportLines.add('');
          for (final sheet in (pilotSheetPaths[t.baseKey] ?? const [])) {
            pilotReportLines.add('- 对比网格：`$sheet`');
          }
          pilotReportLines.add('');
          pilotReportLines.add('| 差分键 | 表情标签 |');
          pilotReportLines.add('| --- | --- |');
          for (final e in res.entries) {
            pilotReportLines.add('| `${e.key}` | ${e.value} |');
          }
          pilotReportLines.add('');
        }
      } else if (options.apply) {
        final merged = SplayTreeMap<String, dynamic>();
        for (final entry in existingExprData.entries) {
          merged[entry.key.toLowerCase()] = entry.value;
        }
        for (final entry in checkpoint.entries) {
          merged[entry.key] = entry.value;
        }
        for (final entry in completedExpr.entries) {
          merged[entry.key] = entry.value;
        }
        final encoded =
            '${const JsonEncoder.withIndent('  ').convert(merged)}\n';
        await _writeAtomically(exprFile, encoded);
        stdout.writeln(
          '[tagger][expressions] 已写回 tool/data/editor_expressions.json（共 ${merged.length} 组）',
        );
      }
    }

    stopwatch.stop();
    final summaryLine =
        '完成！总耗时 ${(stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1)}s | '
        '请求=${usage.requests} | Token=${usage.totalTokens} '
        '(in=${usage.promptTokens}, out=${usage.completionTokens}) | '
        '失败条目=${usage.failedItems}';
    stdout.writeln('[tagger] $summaryLine');

    if (options.pilot) {
      pilotReportLines.add('---');
      pilotReportLines.add('');
      pilotReportLines.add('**统计**：$summaryLine');
      await _writeAtomically(
        File('${pilotOutDir.path}/pilot_report.md'),
        '${pilotReportLines.join('\n')}\n',
      );
      await _writeAtomically(
        File('${pilotOutDir.path}/pilot_results.json'),
        '${const JsonEncoder.withIndent('  ').convert(pilotJsonOutput)}\n',
      );
      stdout.writeln(
        '[tagger] 试跑报告已生成：${pilotOutDir.path}/pilot_report.md',
      );
    }
  } finally {
    httpClient.close();
  }
}

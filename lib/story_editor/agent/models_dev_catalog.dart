import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'ai_settings.dart';
import 'provider_presets.dart';

/// 模型可由用户手动修改的字段标识，用于拉取参数时保护自定义值不被覆盖。
enum ModelProfileField {
  supportsVision,
  supportsThinking,
  reasoningEfforts,
  reasoningEffort,
  contextWindowTokens,
  maxOutputTokens,
}

/// 单次从 `models.dev/api.json` 查询模型参数的结果。
class ModelsDevLookupResult {
  const ModelsDevLookupResult({
    this.profile,
    this.matchedProviderId,
    this.matchedModelId,
    this.error,
  });

  final AiModelProfile? profile;
  final String? matchedProviderId;
  final String? matchedModelId;
  final String? error;

  bool get found => profile != null && error == null;
}

/// 把远程拉取到的模型参数非破坏性地合入当前配置的结果。
class ModelsDevMergeResult {
  const ModelsDevMergeResult({
    required this.profile,
    required this.appliedFields,
    required this.skippedCustomFields,
  });

  final AiModelProfile profile;
  final Set<ModelProfileField> appliedFields;
  final Set<ModelProfileField> skippedCustomFields;
}

/// 按需从 `https://models.dev/api.json` 拉取并在内存中匹配单个模型参数的服务。
///
/// 不随应用打包全量模型目录，仅在用户于专业配置中主动点击「拉取参数」时按需请求，
/// 并在进程内存中缓存解析结果，避免同一会话重复下载。
class ModelsDevCatalogService {
  ModelsDevCatalogService({
    http.Client Function()? clientFactory,
    Uri? catalogUri,
    this.timeout = defaultTimeout,
    this.cacheTtl = defaultCacheTtl,
    DateTime Function()? clock,
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _catalogUri = catalogUri ?? defaultCatalogUri,
       _clock = clock ?? DateTime.now;

  static final Uri defaultCatalogUri = Uri.parse('https://models.dev/api.json');
  static const Duration defaultTimeout = Duration(seconds: 15);
  static const Duration defaultCacheTtl = Duration(minutes: 10);

  /// 全局进程级共享实例，供设置页弹窗复用内存缓存。
  static final ModelsDevCatalogService shared = ModelsDevCatalogService();

  static const List<String> _preferredGlobalProviders = <String>[
    'openai',
    'anthropic',
    'google',
    'deepseek',
    'moonshotai-cn',
    'moonshotai',
    'zhipuai',
    'alibaba',
    'alibaba-cn',
    'xai',
    'mistral',
    'openrouter',
    'siliconflow-cn',
    'siliconflow',
  ];

  final http.Client Function() _clientFactory;
  final Uri _catalogUri;
  final Duration timeout;
  final Duration cacheTtl;
  final DateTime Function() _clock;

  Map<String, _CatalogProvider>? _cachedProviders;
  DateTime? _cachedAt;
  Future<Map<String, _CatalogProvider>>? _inflightFetch;

  void clearCache() {
    _cachedProviders = null;
    _cachedAt = null;
  }

  /// 按需拉取并匹配单个模型 ID（兼容中转站 `vendor/model` 前缀与常见标签后缀）。
  Future<ModelsDevLookupResult> lookupModel(
    String modelId, {
    String? providerPresetId,
    String? baseUrl,
    bool forceRefresh = false,
  }) async {
    final trimmed = modelId.trim();
    if (trimmed.isEmpty) {
      return const ModelsDevLookupResult(error: '请先填写模型 ID。');
    }
    Map<String, _CatalogProvider> catalog;
    try {
      catalog = await _loadCatalog(forceRefresh: forceRefresh);
    } on TimeoutException {
      return const ModelsDevLookupResult(
        error: '连接 models.dev 超时，请稍后重试或直接手动填写参数。',
      );
    } catch (error) {
      final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      return ModelsDevLookupResult(
        error: '拉取 models.dev 参数失败：$raw（不影响手动填写）',
      );
    }

    final preferredProvider = _inferModelsDevProviderId(
      providerPresetId: providerPresetId,
      baseUrl: baseUrl,
      modelId: trimmed,
    );
    final match = _matchModel(
      catalog,
      trimmed,
      preferredProviderId: preferredProvider,
    );
    if (match == null) {
      return ModelsDevLookupResult(
        error: '在 models.dev 中未匹配到模型「$trimmed」，请手动填写参数。',
      );
    }
    return ModelsDevLookupResult(
      profile: match.profile.copyWith(modelId: trimmed),
      matchedProviderId: match.providerId,
      matchedModelId: match.modelId,
    );
  }

  /// 将拉取到的模型参数合并到当前画像，绝不覆盖 [userModifiedFields] 中用户手动改过的字段。
  static ModelsDevMergeResult mergeProfile({
    required AiModelProfile current,
    required AiModelProfile fetched,
    Set<ModelProfileField> userModifiedFields = const <ModelProfileField>{},
  }) {
    final applied = <ModelProfileField>{};
    final skipped = <ModelProfileField>{};

    var supportsVision = current.supportsVision;
    if (userModifiedFields.contains(ModelProfileField.supportsVision)) {
      skipped.add(ModelProfileField.supportsVision);
    } else {
      supportsVision = fetched.supportsVision;
      applied.add(ModelProfileField.supportsVision);
    }

    var supportsThinking = current.supportsThinking;
    if (userModifiedFields.contains(ModelProfileField.supportsThinking)) {
      skipped.add(ModelProfileField.supportsThinking);
    } else {
      supportsThinking = fetched.supportsThinking;
      applied.add(ModelProfileField.supportsThinking);
    }

    var reasoningEfforts = current.reasoningEfforts;
    var reasoningEffort = current.reasoningEffort;
    if (fetched.reasoningEfforts.isNotEmpty) {
      if (userModifiedFields.contains(ModelProfileField.reasoningEfforts)) {
        skipped.add(ModelProfileField.reasoningEfforts);
      } else {
        reasoningEfforts = fetched.reasoningEfforts;
        applied.add(ModelProfileField.reasoningEfforts);
        if (!userModifiedFields.contains(ModelProfileField.reasoningEffort) &&
            reasoningEffort.isNotEmpty &&
            !reasoningEfforts.contains(reasoningEffort)) {
          reasoningEffort = '';
        }
      }
    }

    int? contextWindowTokens = current.contextWindowTokens;
    if (fetched.contextWindowTokens != null) {
      if (userModifiedFields.contains(ModelProfileField.contextWindowTokens)) {
        skipped.add(ModelProfileField.contextWindowTokens);
      } else {
        contextWindowTokens = fetched.contextWindowTokens;
        applied.add(ModelProfileField.contextWindowTokens);
      }
    }

    int? maxOutputTokens = current.maxOutputTokens;
    if (fetched.maxOutputTokens != null) {
      if (userModifiedFields.contains(ModelProfileField.maxOutputTokens)) {
        skipped.add(ModelProfileField.maxOutputTokens);
      } else {
        maxOutputTokens = fetched.maxOutputTokens;
        applied.add(ModelProfileField.maxOutputTokens);
      }
    }

    final displayName = current.displayName.trim().isNotEmpty
        ? current.displayName
        : fetched.displayName;

    return ModelsDevMergeResult(
      profile: current.copyWith(
        displayName: displayName,
        supportsVision: supportsVision,
        supportsThinking: supportsThinking,
        reasoningEfforts: reasoningEfforts,
        reasoningEffort: reasoningEffort,
        contextWindowTokens: contextWindowTokens,
        maxOutputTokens: maxOutputTokens,
      ),
      appliedFields: Set<ModelProfileField>.unmodifiable(applied),
      skippedCustomFields: Set<ModelProfileField>.unmodifiable(skipped),
    );
  }

  Future<Map<String, _CatalogProvider>> _loadCatalog({
    bool forceRefresh = false,
  }) async {
    final now = _clock();
    final cached = _cachedProviders;
    final cachedAt = _cachedAt;
    if (!forceRefresh &&
        cached != null &&
        cachedAt != null &&
        now.difference(cachedAt) < cacheTtl) {
      return cached;
    }
    if (!forceRefresh && _inflightFetch != null) {
      return _inflightFetch!;
    }
    final future = _fetchAndParse();
    _inflightFetch = future;
    try {
      final parsed = await future;
      _cachedProviders = parsed;
      _cachedAt = _clock();
      return parsed;
    } finally {
      if (identical(_inflightFetch, future)) {
        _inflightFetch = null;
      }
    }
  }

  Future<Map<String, _CatalogProvider>> _fetchAndParse() async {
    final client = _clientFactory();
    try {
      final response = await client
          .get(
            _catalogUri,
            headers: const <String, String>{
              'Accept': 'application/json',
              'User-Agent': 'ArkArchive/1.0',
            },
          )
          .timeout(timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw Exception('HTTP ${response.statusCode}');
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map) {
        throw const FormatException('响应格式不是 JSON 对象');
      }
      return _parseCatalog(decoded);
    } finally {
      client.close();
    }
  }

  static Map<String, _CatalogProvider> _parseCatalog(Map<Object?, Object?> raw) {
    final result = <String, _CatalogProvider>{};
    for (final entry in raw.entries) {
      final providerId = entry.key?.toString().trim() ?? '';
      if (providerId.isEmpty) continue;
      final value = entry.value;
      if (value is! Map) continue;
      final rawModels = value['models'];
      if (rawModels is! Map) continue;
      final models = <String, _CatalogModel>{};
      for (final modelEntry in rawModels.entries) {
        final modelKey = modelEntry.key?.toString().trim() ?? '';
        final modelRaw = modelEntry.value;
        if (modelKey.isEmpty || modelRaw is! Map) continue;
        final parsed = _parseModel(modelKey, modelRaw);
        if (parsed != null) models[modelKey] = parsed;
      }
      if (models.isNotEmpty) {
        result[providerId] = _CatalogProvider(id: providerId, models: models);
      }
    }
    return result;
  }

  static _CatalogModel? _parseModel(
    String modelKey,
    Map<Object?, Object?> raw,
  ) {
    final id = (raw['id']?.toString().trim() ?? '').isNotEmpty
        ? raw['id'].toString().trim()
        : modelKey;
    final name = raw['name']?.toString().trim() ?? '';
    final canonical = raw['canonical_model_id']?.toString().trim() ?? '';
    final status = raw['status']?.toString().trim().toLowerCase() ?? '';

    var supportsVision = false;
    final modalities = raw['modalities'];
    if (modalities is Map) {
      final input = modalities['input'];
      if (input is List) {
        supportsVision = input.any(
          (item) => item?.toString().trim().toLowerCase() == 'image',
        );
      }
    }

    var supportsThinking = raw['reasoning'] == true;
    final efforts = <String>[];
    final reasoningOptions = raw['reasoning_options'];
    if (reasoningOptions is List) {
      for (final opt in reasoningOptions) {
        if (opt is! Map) continue;
        final type = opt['type']?.toString().trim().toLowerCase() ?? '';
        if (type == 'effort' || type == 'toggle' || type == 'budget_tokens') {
          supportsThinking = true;
        }
        if (type == 'effort') {
          final values = opt['values'];
          if (values is List) {
            for (final v in values) {
              final text = v?.toString().trim() ?? '';
              if (text.isEmpty || text.toLowerCase() == 'default') continue;
              if (!efforts.contains(text)) efforts.add(text);
            }
          }
        }
      }
    }
    // 兼容 models.dev v2 的 capabilities.reasoning 结构。
    final capabilities = raw['capabilities'];
    if (capabilities is Map) {
      final capReasoning = capabilities['reasoning'];
      if (capReasoning is Map) {
        supportsThinking = true;
        final effort = capReasoning['effort'];
        if (effort is List) {
          for (final v in effort) {
            final text = v?.toString().trim() ?? '';
            if (text.isEmpty || text.toLowerCase() == 'default') continue;
            if (!efforts.contains(text)) efforts.add(text);
          }
        }
      }
    }

    int? contextTokens;
    int? maxOutputTokens;
    final limit = raw['limit'];
    if (limit is Map) {
      contextTokens = AiModelProfile.parseContextWindowTokens(limit['context']);
      maxOutputTokens = AiModelProfile.parseContextWindowTokens(limit['output']);
    }

    return _CatalogModel(
      id: id,
      canonicalId: canonical,
      deprecated: status == 'deprecated',
      profile: AiModelProfile(
        modelId: id,
        displayName: name,
        supportsVision: supportsVision,
        supportsThinking: supportsThinking,
        reasoningEfforts: List<String>.unmodifiable(efforts),
        contextWindowTokens: contextTokens,
        maxOutputTokens: maxOutputTokens,
      ),
    );
  }

  static String? _inferModelsDevProviderId({
    String? providerPresetId,
    String? baseUrl,
    required String modelId,
  }) {
    final preset = providerPresetId == null
        ? null
        : chatProviderPresetById(providerPresetId);
    if (preset?.modelsDevProviderId != null) {
      return preset!.modelsDevProviderId;
    }
    final uri = Uri.tryParse((baseUrl ?? '').trim());
    final host = uri?.host.toLowerCase() ?? '';
    if (host.contains('deepseek.com')) return 'deepseek';
    if (host.contains('moonshot.cn')) return 'moonshotai-cn';
    if (host.contains('moonshot.ai')) return 'moonshotai';
    if (host.contains('bigmodel.cn') || host.contains('z.ai')) {
      return 'zhipuai';
    }
    if (host.contains('api.openai.com')) return 'openai';
    if (host.contains('api.anthropic.com')) return 'anthropic';
    if (host.contains('generativelanguage.googleapis.com')) return 'google';
    if (host.contains('openrouter.ai')) return 'openrouter';
    if (host.contains('siliconflow.cn')) return 'siliconflow-cn';
    if (host.contains('siliconflow.com')) return 'siliconflow';

    final slash = modelId.indexOf('/');
    if (slash > 0) {
      final prefix = modelId.substring(0, slash).trim().toLowerCase();
      return switch (prefix) {
        'openai' => 'openai',
        'anthropic' => 'anthropic',
        'google' => 'google',
        'deepseek' || 'deepseek-ai' => 'deepseek',
        'moonshot' || 'moonshotai' => 'moonshotai-cn',
        'zhipu' || 'zhipuai' || 'zai-org' => 'zhipuai',
        _ => null,
      };
    }
    return null;
  }

  /// 归一化模型 ID，去掉常见中转站前缀（如 `vendor/`）、标签后缀（如 `:free`）及大小写差异。
  static String normalizeModelId(String raw) {
    var value = raw.trim().toLowerCase();
    if (value.isEmpty) return '';
    final colon = value.indexOf(':');
    if (colon > 0) {
      value = value.substring(0, colon);
    }
    final slash = value.lastIndexOf('/');
    if (slash != -1 && slash + 1 < value.length) {
      value = value.substring(slash + 1);
    }
    return value.trim();
  }

  static String _looseNormalizeModelId(String raw) =>
      normalizeModelId(raw).replaceAll(RegExp(r'[._\s]+'), '-');

  static _CatalogMatch? _matchModel(
    Map<String, _CatalogProvider> catalog,
    String query, {
    String? preferredProviderId,
  }) {
    final exactLower = query.trim().toLowerCase();
    final normalized = normalizeModelId(query);
    final loose = _looseNormalizeModelId(query);

    final orderedProviders = <_CatalogProvider>[];
    final visited = <String>{};
    void addProvider(String? id) {
      if (id == null || !visited.add(id)) return;
      final provider = catalog[id];
      if (provider != null) orderedProviders.add(provider);
    }

    addProvider(preferredProviderId);
    for (final id in _preferredGlobalProviders) {
      addProvider(id);
    }
    for (final id in catalog.keys) {
      addProvider(id);
    }

    // 第 1 轮：在首选供应商内做精确/归一化匹配（非废弃优先）。
    if (preferredProviderId != null) {
      final preferred = catalog[preferredProviderId];
      if (preferred != null) {
        final hit = _matchInProvider(
          preferred,
          exactLower: exactLower,
          normalized: normalized,
          loose: loose,
        );
        if (hit != null) return hit;
      }
    }

    // 第 2 轮：全局精确键匹配。
    for (final provider in orderedProviders) {
      final hit = _matchInProvider(
        provider,
        exactLower: exactLower,
        normalized: '',
        loose: '',
      );
      if (hit != null) return hit;
    }

    // 第 3 轮：全局归一化 / canonical_model_id 匹配（兼容中转站 `vendor/model`）。
    for (final provider in orderedProviders) {
      final hit = _matchInProvider(
        provider,
        exactLower: '',
        normalized: normalized,
        loose: loose,
      );
      if (hit != null) return hit;
    }

    return null;
  }

  static _CatalogMatch? _matchInProvider(
    _CatalogProvider provider, {
    required String exactLower,
    required String normalized,
    required String loose,
  }) {
    _CatalogMatch? deprecatedFallback;
    if (exactLower.isNotEmpty) {
      for (final entry in provider.models.entries) {
        if (entry.key.toLowerCase() == exactLower ||
            entry.value.id.toLowerCase() == exactLower) {
          final hit = _CatalogMatch(
            providerId: provider.id,
            modelId: entry.value.id,
            profile: entry.value.profile,
          );
          if (!entry.value.deprecated) return hit;
          deprecatedFallback ??= hit;
        }
      }
    }
    if (normalized.isNotEmpty) {
      for (final entry in provider.models.entries) {
        final model = entry.value;
        final candidates = <String>[
          normalizeModelId(entry.key),
          normalizeModelId(model.id),
          if (model.canonicalId.isNotEmpty) normalizeModelId(model.canonicalId),
        ];
        if (candidates.contains(normalized)) {
          final hit = _CatalogMatch(
            providerId: provider.id,
            modelId: model.id,
            profile: model.profile,
          );
          if (!model.deprecated) return hit;
          deprecatedFallback ??= hit;
        }
      }
    }
    if (loose.isNotEmpty) {
      for (final entry in provider.models.entries) {
        final model = entry.value;
        final candidates = <String>[
          _looseNormalizeModelId(entry.key),
          _looseNormalizeModelId(model.id),
          if (model.canonicalId.isNotEmpty)
            _looseNormalizeModelId(model.canonicalId),
        ];
        if (candidates.contains(loose)) {
          final hit = _CatalogMatch(
            providerId: provider.id,
            modelId: model.id,
            profile: model.profile,
          );
          if (!model.deprecated) return hit;
          deprecatedFallback ??= hit;
        }
      }
    }
    return deprecatedFallback;
  }
}

class _CatalogProvider {
  const _CatalogProvider({required this.id, required this.models});

  final String id;
  final Map<String, _CatalogModel> models;
}

class _CatalogModel {
  const _CatalogModel({
    required this.id,
    required this.canonicalId,
    required this.deprecated,
    required this.profile,
  });

  final String id;
  final String canonicalId;
  final bool deprecated;
  final AiModelProfile profile;
}

class _CatalogMatch {
  const _CatalogMatch({
    required this.providerId,
    required this.modelId,
    required this.profile,
  });

  final String providerId;
  final String modelId;
  final AiModelProfile profile;
}

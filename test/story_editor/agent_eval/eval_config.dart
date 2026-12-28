import 'dart:convert';
import 'dart:io';

/// 评估跑道的生图模式。
enum EvalImageMode {
  /// 使用本地 `EvalMockImageGenClient` 零成本跑通生图全链路。
  mock,

  /// 请求真实配置的 OpenAI 兼容生图服务。
  real,

  /// 禁用生图；标记 `requiresImageGen` 的场景将自动跳过。
  disabled;

  static EvalImageMode parse(String? raw, {EvalImageMode fallback = mock}) {
    final normalized = raw?.trim().toLowerCase() ?? '';
    return switch (normalized) {
      'mock' => EvalImageMode.mock,
      'real' => EvalImageMode.real,
      'disabled' || 'off' || 'none' => EvalImageMode.disabled,
      _ => fallback,
    };
  }
}

/// 无头全链路调试跑道的运行配置。
///
/// 环境变量（`AGENT_EVAL_*`）优先级高于本地配置文件（默认 `.temp/agent_eval.json`，
/// 可通过 `AGENT_EVAL_CONFIG` 指定路径）。
class AgentEvalConfig {
  const AgentEvalConfig({
    this.chatBaseUrl = '',
    this.chatApiKey = '',
    this.chatModelId = '',
    this.supportsVision = true,
    this.reasoningEffort = '',
    this.allowLanHttp = false,
    this.contextWindowTokens = 256000,
    this.imageMode = EvalImageMode.mock,
    this.imageBaseUrl = '',
    this.imageApiKey = '',
    this.imageModelId = '',
    this.imageAllowLanHttp = false,
    this.maxModelRequestsPerTurn = 20,
    this.maxModelRequestsPerCase = 45,
    this.caseTimeoutSeconds = 300,
    this.cases = const <String>[],
    this.outputDir = '.temp/agent_eval',
    this.assetCacheDir = '.temp/agent_eval_cache',
    this.enableOfficialAssetDownload = true,
  });

  static const String defaultConfigPath = '.temp/agent_eval.json';
  static const String defaultMockImageBaseUrl = 'https://mock-image.local/v1';
  static const String defaultMockImageModelId = 'mock-image-1';
  static const String defaultMockImageApiKey = 'mock-eval-image-key';

  // 对话模型配置
  final String chatBaseUrl;
  final String chatApiKey;
  final String chatModelId;
  final bool supportsVision;
  final String reasoningEffort;
  final bool allowLanHttp;
  final int contextWindowTokens;

  // 生图配置
  final EvalImageMode imageMode;
  final String imageBaseUrl;
  final String imageApiKey;
  final String imageModelId;
  final bool imageAllowLanHttp;

  // 运行护栏与输出选项
  final int maxModelRequestsPerTurn;
  final int maxModelRequestsPerCase;
  final int caseTimeoutSeconds;
  final List<String> cases;
  final String outputDir;
  final String assetCacheDir;
  final bool enableOfficialAssetDownload;

  /// 所有需要在落盘与控制台输出中强制脱敏的密钥值。
  List<String> get secrets => [
    if (chatApiKey.trim().isNotEmpty) chatApiKey.trim(),
    if (imageApiKey.trim().isNotEmpty) imageApiKey.trim(),
  ];

  /// 校验真实对话跑道必需的最小字段，缺失时返回中文提示列表。
  List<String> validateForLive() {
    final errors = <String>[];
    if (chatBaseUrl.trim().isEmpty) {
      errors.add('缺少 chatBaseUrl（环境变量 AGENT_EVAL_CHAT_BASE_URL）');
    }
    if (chatApiKey.trim().isEmpty) {
      errors.add('缺少 chatApiKey（环境变量 AGENT_EVAL_CHAT_API_KEY）');
    }
    if (chatModelId.trim().isEmpty) {
      errors.add('缺少 chatModelId（环境变量 AGENT_EVAL_CHAT_MODEL）');
    }
    if (imageMode == EvalImageMode.real) {
      if (imageBaseUrl.trim().isEmpty) {
        errors.add('imageMode=real 时缺少 imageBaseUrl（AGENT_EVAL_IMAGE_BASE_URL）');
      }
      if (imageApiKey.trim().isEmpty) {
        errors.add('imageMode=real 时缺少 imageApiKey（AGENT_EVAL_IMAGE_API_KEY）');
      }
      if (imageModelId.trim().isEmpty) {
        errors.add('imageMode=real 时缺少 imageModelId（AGENT_EVAL_IMAGE_MODEL）');
      }
    }
    return errors;
  }

  /// 生成不含任何明文密钥的脱敏摘要映射，用于写入 `summary.json` / `summary.md`。
  Map<String, Object?> toSafeSummaryJson() => <String, Object?>{
    'chatBaseUrl': redactEvalSecrets(chatBaseUrl, secrets),
    'chatModelId': chatModelId,
    'chatApiKeySet': chatApiKey.trim().isNotEmpty,
    'supportsVision': supportsVision,
    'reasoningEffort': reasoningEffort,
    'allowLanHttp': allowLanHttp,
    'contextWindowTokens': contextWindowTokens,
    'imageMode': imageMode.name,
    'imageBaseUrl': imageMode == EvalImageMode.mock && imageBaseUrl.isEmpty
        ? defaultMockImageBaseUrl
        : redactEvalSecrets(imageBaseUrl, secrets),
    'imageModelId': imageMode == EvalImageMode.mock && imageModelId.isEmpty
        ? defaultMockImageModelId
        : imageModelId,
    'imageApiKeySet': imageApiKey.trim().isNotEmpty,
    'imageAllowLanHttp': imageAllowLanHttp,
    'maxModelRequestsPerTurn': maxModelRequestsPerTurn,
    'maxModelRequestsPerCase': maxModelRequestsPerCase,
    'caseTimeoutSeconds': caseTimeoutSeconds,
    'cases': cases,
    'outputDir': outputDir,
    'assetCacheDir': assetCacheDir,
    'enableOfficialAssetDownload': enableOfficialAssetDownload,
  };

  /// 从环境变量与可选 JSON 配置文件合并加载配置。
  ///
  /// [environment] 可在单测中显式注入，默认读取 `Platform.environment`。
  /// [configPath] 优先级：`configPath` 参数 > `AGENT_EVAL_CONFIG` 环境变量 > 默认路径。
  static AgentEvalConfig load({
    Map<String, String>? environment,
    String? configPath,
  }) {
    final env = environment ?? Platform.environment;
    final resolvedPath = _firstNonEmpty(
      configPath,
      env['AGENT_EVAL_CONFIG'],
      defaultConfigPath,
    );
    final fileMap = _readJsonFile(resolvedPath);
    return fromSources(fileJson: fileMap, environment: env);
  }

  /// 从已解析的 JSON Map 和环境变量 Map 合并生成配置（环境变量优先）。
  static AgentEvalConfig fromSources({
    Map<String, Object?> fileJson = const <String, Object?>{},
    Map<String, String> environment = const <String, String>{},
  }) {
    final chatSection = _asMap(fileJson['chat']);
    final imageSection = _asMap(fileJson['image']);

    String readString(
      String envKey,
      List<Object?> fallbacks, {
      String defaultValue = '',
    }) {
      if (environment.containsKey(envKey)) {
        final value = environment[envKey]!;
        if (value.trim().isNotEmpty) return value.trim();
      }
      for (final item in fallbacks) {
        if (item is String && item.trim().isNotEmpty) return item.trim();
      }
      return defaultValue;
    }

    String readStringAllowEmpty(
      String envKey,
      List<Object?> fallbacks, {
      String defaultValue = '',
    }) {
      if (environment.containsKey(envKey)) {
        return environment[envKey]!.trim();
      }
      for (final item in fallbacks) {
        if (item is String) return item.trim();
      }
      return defaultValue;
    }

    bool readBool(
      String envKey,
      List<Object?> fallbacks, {
      required bool defaultValue,
    }) {
      final envRaw = environment[envKey];
      final parsedEnv = _parseBool(envRaw);
      if (parsedEnv != null) return parsedEnv;
      for (final item in fallbacks) {
        final parsed = _parseBool(item);
        if (parsed != null) return parsed;
      }
      return defaultValue;
    }

    int readInt(
      String envKey,
      List<Object?> fallbacks, {
      required int defaultValue,
      int min = 1,
    }) {
      final envRaw = environment[envKey];
      final parsedEnv = _parseInt(envRaw);
      if (parsedEnv != null && parsedEnv >= min) return parsedEnv;
      for (final item in fallbacks) {
        final parsed = _parseInt(item);
        if (parsed != null && parsed >= min) return parsed;
      }
      return defaultValue;
    }

    final rawCasesEnv = environment['AGENT_EVAL_CASES'];
    final List<String> cases;
    if (rawCasesEnv != null && rawCasesEnv.trim().isNotEmpty) {
      cases = _parseCases(rawCasesEnv);
    } else if (environment.containsKey('AGENT_EVAL_CASES') &&
        rawCasesEnv?.trim() == '') {
      cases = const <String>[];
    } else {
      cases = _parseCases(fileJson['cases']);
    }

    final rawImageMode =
        environment['AGENT_EVAL_IMAGE_MODE'] ??
        (imageSection['mode'] as String?) ??
        (fileJson['imageMode'] as String?);

    return AgentEvalConfig(
      chatBaseUrl: readString(
        'AGENT_EVAL_CHAT_BASE_URL',
        [fileJson['chatBaseUrl'], chatSection['baseUrl']],
      ),
      chatApiKey: readString(
        'AGENT_EVAL_CHAT_API_KEY',
        [fileJson['chatApiKey'], chatSection['apiKey']],
      ),
      chatModelId: readString(
        'AGENT_EVAL_CHAT_MODEL',
        [fileJson['chatModelId'], chatSection['modelId'], chatSection['model']],
      ),
      supportsVision: readBool(
        'AGENT_EVAL_SUPPORTS_VISION',
        [fileJson['supportsVision'], chatSection['supportsVision']],
        defaultValue: true,
      ),
      reasoningEffort: readStringAllowEmpty(
        'AGENT_EVAL_REASONING_EFFORT',
        [fileJson['reasoningEffort'], chatSection['reasoningEffort']],
      ),
      allowLanHttp: readBool(
        'AGENT_EVAL_ALLOW_LAN_HTTP',
        [fileJson['allowLanHttp'], chatSection['allowLanHttp']],
        defaultValue: false,
      ),
      contextWindowTokens: readInt(
        'AGENT_EVAL_CONTEXT_WINDOW_TOKENS',
        [fileJson['contextWindowTokens'], chatSection['contextWindowTokens']],
        defaultValue: 256000,
      ),
      imageMode: EvalImageMode.parse(rawImageMode),
      imageBaseUrl: readString(
        'AGENT_EVAL_IMAGE_BASE_URL',
        [fileJson['imageBaseUrl'], imageSection['baseUrl']],
      ),
      imageApiKey: readString(
        'AGENT_EVAL_IMAGE_API_KEY',
        [fileJson['imageApiKey'], imageSection['apiKey']],
      ),
      imageModelId: readString(
        'AGENT_EVAL_IMAGE_MODEL',
        [
          fileJson['imageModelId'],
          imageSection['modelId'],
          imageSection['model'],
        ],
      ),
      imageAllowLanHttp: readBool(
        'AGENT_EVAL_IMAGE_ALLOW_LAN_HTTP',
        [fileJson['imageAllowLanHttp'], imageSection['allowLanHttp']],
        defaultValue: false,
      ),
      maxModelRequestsPerTurn: readInt(
        'AGENT_EVAL_MAX_REQUESTS_PER_TURN',
        [fileJson['maxModelRequestsPerTurn']],
        defaultValue: 20,
      ),
      maxModelRequestsPerCase: readInt(
        'AGENT_EVAL_MAX_REQUESTS_PER_CASE',
        [fileJson['maxModelRequestsPerCase']],
        defaultValue: 45,
      ),
      caseTimeoutSeconds: readInt(
        'AGENT_EVAL_CASE_TIMEOUT_SECONDS',
        [fileJson['caseTimeoutSeconds']],
        defaultValue: 300,
        min: 0,
      ),
      cases: List<String>.unmodifiable(cases),
      outputDir: readString(
        'AGENT_EVAL_OUTPUT_DIR',
        [fileJson['outputDir']],
        defaultValue: '.temp/agent_eval',
      ),
      assetCacheDir: readString(
        'AGENT_EVAL_ASSET_CACHE_DIR',
        [fileJson['assetCacheDir']],
        defaultValue: '.temp/agent_eval_cache',
      ),
      enableOfficialAssetDownload: readBool(
        'AGENT_EVAL_ENABLE_OFFICIAL_ASSET_DOWNLOAD',
        [fileJson['enableOfficialAssetDownload']],
        defaultValue: true,
      ),
    );
  }

  AgentEvalConfig copyWith({
    String? chatBaseUrl,
    String? chatApiKey,
    String? chatModelId,
    bool? supportsVision,
    String? reasoningEffort,
    bool? allowLanHttp,
    int? contextWindowTokens,
    EvalImageMode? imageMode,
    String? imageBaseUrl,
    String? imageApiKey,
    String? imageModelId,
    bool? imageAllowLanHttp,
    int? maxModelRequestsPerTurn,
    int? maxModelRequestsPerCase,
    int? caseTimeoutSeconds,
    List<String>? cases,
    String? outputDir,
    String? assetCacheDir,
    bool? enableOfficialAssetDownload,
  }) => AgentEvalConfig(
    chatBaseUrl: chatBaseUrl ?? this.chatBaseUrl,
    chatApiKey: chatApiKey ?? this.chatApiKey,
    chatModelId: chatModelId ?? this.chatModelId,
    supportsVision: supportsVision ?? this.supportsVision,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    allowLanHttp: allowLanHttp ?? this.allowLanHttp,
    contextWindowTokens: contextWindowTokens ?? this.contextWindowTokens,
    imageMode: imageMode ?? this.imageMode,
    imageBaseUrl: imageBaseUrl ?? this.imageBaseUrl,
    imageApiKey: imageApiKey ?? this.imageApiKey,
    imageModelId: imageModelId ?? this.imageModelId,
    imageAllowLanHttp: imageAllowLanHttp ?? this.imageAllowLanHttp,
    maxModelRequestsPerTurn:
        maxModelRequestsPerTurn ?? this.maxModelRequestsPerTurn,
    maxModelRequestsPerCase:
        maxModelRequestsPerCase ?? this.maxModelRequestsPerCase,
    caseTimeoutSeconds: caseTimeoutSeconds ?? this.caseTimeoutSeconds,
    cases: cases ?? this.cases,
    outputDir: outputDir ?? this.outputDir,
    assetCacheDir: assetCacheDir ?? this.assetCacheDir,
    enableOfficialAssetDownload:
        enableOfficialAssetDownload ?? this.enableOfficialAssetDownload,
  );

  static Map<String, Object?> _readJsonFile(String path) {
    final file = File(path);
    if (!file.existsSync()) return const <String, Object?>{};
    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) {
        return decoded.map(
          (key, value) => MapEntry<String, Object?>(key.toString(), value),
        );
      }
    } catch (error) {
      stderr.writeln('[agent_eval] 配置文件读取失败（$path）：$error');
    }
    return const <String, Object?>{};
  }

  static Map<String, Object?> _asMap(Object? raw) {
    if (raw is! Map) return const <String, Object?>{};
    return raw.map(
      (key, value) => MapEntry<String, Object?>(key.toString(), value),
    );
  }

  static String _firstNonEmpty(String? a, String? b, String fallback) {
    if (a != null && a.trim().isNotEmpty) return a.trim();
    if (b != null && b.trim().isNotEmpty) return b.trim();
    return fallback;
  }

  static bool? _parseBool(Object? raw) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) {
      final lower = raw.trim().toLowerCase();
      if (const {'1', 'true', 'yes', 'on'}.contains(lower)) return true;
      if (const {'0', 'false', 'no', 'off'}.contains(lower)) return false;
    }
    return null;
  }

  static int? _parseInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.isFinite ? raw.round() : null;
    if (raw is String) return int.tryParse(raw.trim());
    return null;
  }

  static List<String> _parseCases(Object? raw) {
    if (raw is String) {
      return raw
          .split(',')
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
    if (raw is List) {
      return raw
          .map((item) => item?.toString().trim() ?? '')
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }
}

final RegExp _bearerSecretPattern = RegExp(
  r'Bearer\s+[A-Za-z0-9._\-~+/=]+',
  caseSensitive: false,
);
final RegExp _skSecretPattern = RegExp(r'\bsk-[A-Za-z0-9_\-]{6,}');

/// 对任意待落盘或打印的文本执行密钥脱敏。
///
/// 替换配置中的显式密钥、`Bearer <token>` 以及常见的 `sk-...` 密钥模式。
String redactEvalSecrets(String text, Iterable<String> secrets) {
  var result = text;
  final sorted = secrets
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toSet()
      .toList()
    // 先替换长密钥，避免短子串提前截断长密钥的脱敏。
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final secret in sorted) {
    result = result.replaceAll(secret, '***');
  }
  result = result.replaceAll(_bearerSecretPattern, 'Bearer ***');
  result = result.replaceAll(_skSecretPattern, '***');
  return result;
}

/// 递归对 JSON 可序列化结构中的所有字符串字段执行密钥脱敏。
Object? redactEvalJsonValue(Object? value, Iterable<String> secrets) {
  if (value is String) return redactEvalSecrets(value, secrets);
  if (value is List) {
    return [for (final item in value) redactEvalJsonValue(item, secrets)];
  }
  if (value is Map) {
    return <String, Object?>{
      for (final entry in value.entries)
        redactEvalSecrets(entry.key.toString(), secrets): redactEvalJsonValue(
          entry.value,
          secrets,
        ),
    };
  }
  return value;
}

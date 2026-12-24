import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, listEquals;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// AI 设置持久化记录地址，仅保存非敏感配置，绝不写入明文 API Key。
final Uri aiSettingsRecordUri = Uri.parse(
  'https://local.invalid/story-editor-ai-settings-v1',
);

/// 服务地址校验结果。
class EndpointValidationResult {
  const EndpointValidationResult.invalid(this.error)
    : baseUrl = '',
      plaintextWarning = null,
      actualRequestUrl = null,
      modelsUrl = null,
      generationsUrl = null,
      editsUrl = null;

  const EndpointValidationResult.valid({
    required this.baseUrl,
    this.plaintextWarning,
    this.actualRequestUrl,
    this.modelsUrl,
    this.generationsUrl,
    this.editsUrl,
  }) : error = null;

  /// 规范化后的根地址（保留路径前缀，已去除末尾斜杠与接口后缀）。
  final String baseUrl;
  final String? error;
  final String? plaintextWarning;
  final String? actualRequestUrl;
  final String? modelsUrl;
  final String? generationsUrl;
  final String? editsUrl;

  bool get isValid => error == null && baseUrl.isNotEmpty;
  bool get hasPlaintextWarning => plaintextWarning != null;
  String get normalizedBaseUrl => baseUrl;
}

/// 生图响应下载链接的放行判定。
class DownloadUrlDecision {
  const DownloadUrlDecision({
    required this.allowed,
    this.sameOriginAsEndpoint = false,
    this.error,
  });

  final bool allowed;

  /// 与配置的生图端点是否同源；仅同源且未发生跨源重定向时才可携带 Bearer Key。
  final bool sameOriginAsEndpoint;
  final String? error;

  bool get isAllowed => allowed;
  bool get sendBearerKey => allowed && sameOriginAsEndpoint;
}

/// AI 端点地址规范化与安全校验。
class AiEndpointValidator {
  AiEndpointValidator._();

  static const _chatSuffixes = ['/chat/completions'];
  static const _imageSuffixes = ['/images/generations', '/images/edits'];
  static const _metadataHostNames = {
    'metadata',
    'metadata.google.internal',
    'metadata.goog',
    'instance-data',
    'instance-data.ec2.internal',
  };
  static const _plaintextWarning =
      '当前使用明文 HTTP 传输，仅建议在受信任的本地网络连接自建服务，API Key 可能被同网段设备截获。';

  static EndpointValidationResult normalizeChatBaseUrl(
    String raw, {
    bool allowLanHttp = false,
  }) {
    final normalized = _normalizeBase(
      raw,
      allowLanHttp: allowLanHttp,
      suffixes: _chatSuffixes,
    );
    if (normalized.error != null) {
      return EndpointValidationResult.invalid(normalized.error);
    }
    final base = normalized.baseUrl;
    return EndpointValidationResult.valid(
      baseUrl: base,
      plaintextWarning: normalized.warning,
      actualRequestUrl: '$base/chat/completions',
      modelsUrl: '$base/models',
    );
  }

  static EndpointValidationResult normalizeImageBaseUrl(
    String raw, {
    bool allowLanHttp = false,
  }) {
    final normalized = _normalizeBase(
      raw,
      allowLanHttp: allowLanHttp,
      suffixes: _imageSuffixes,
    );
    if (normalized.error != null) {
      return EndpointValidationResult.invalid(normalized.error);
    }
    final base = normalized.baseUrl;
    return EndpointValidationResult.valid(
      baseUrl: base,
      plaintextWarning: normalized.warning,
      modelsUrl: '$base/models',
      generationsUrl: '$base/images/generations',
      editsUrl: '$base/images/edits',
    );
  }

  /// 判定生图响应返回的图片链接是否允许下载。
  ///
  /// 同源链接沿用端点自身的协议策略（允许局域网明文 HTTP 时放行），
  /// 跨源链接必须是公网 HTTPS，且不得携带端点 API Key。
  static DownloadUrlDecision validateImageDownloadUrl(
    Uri url, {
    Uri? configuredImageBaseUrl,
    bool allowLanHttp = false,
  }) {
    final scheme = url.scheme.toLowerCase();
    final host = url.host.toLowerCase();
    if (scheme != 'http' && scheme != 'https') {
      return const DownloadUrlDecision(
        allowed: false,
        error: '图片链接仅支持 HTTP 或 HTTPS 协议',
      );
    }
    if (host.isEmpty) {
      return const DownloadUrlDecision(allowed: false, error: '图片链接缺少主机地址');
    }
    if (isMetadataOrLinkLocalHost(host)) {
      return const DownloadUrlDecision(
        allowed: false,
        error: '禁止下载云元数据或链路本地地址',
      );
    }

    final sameOrigin =
        configuredImageBaseUrl != null &&
        originOf(url) == originOf(configuredImageBaseUrl);
    if (sameOrigin) {
      if (scheme == 'https') {
        return const DownloadUrlDecision(
          allowed: true,
          sameOriginAsEndpoint: true,
        );
      }
      if (!allowLanHttp) {
        return const DownloadUrlDecision(
          allowed: false,
          sameOriginAsEndpoint: true,
          error: '生图端点仅允许 HTTPS',
        );
      }
      if (!isPrivateOrLoopbackHost(host)) {
        return const DownloadUrlDecision(
          allowed: false,
          sameOriginAsEndpoint: true,
          error: '不允许通过明文 HTTP 访问公网地址',
        );
      }
      return const DownloadUrlDecision(
        allowed: true,
        sameOriginAsEndpoint: true,
      );
    }

    if (scheme != 'https') {
      return const DownloadUrlDecision(
        allowed: false,
        error: '跨源图片下载必须使用 HTTPS',
      );
    }
    if (isPrivateOrLoopbackHost(host)) {
      return const DownloadUrlDecision(
        allowed: false,
        error: '跨源图片下载不允许访问本地或内网地址',
      );
    }
    return const DownloadUrlDecision(
      allowed: true,
      sameOriginAsEndpoint: false,
    );
  }

  /// 是否为回环或 RFC1918 私网地址。
  static bool isPrivateOrLoopbackHost(String host) {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) return false;
    if (normalized == 'localhost' || normalized.endsWith('.localhost')) {
      return true;
    }
    final v4 = _parseIpv4(normalized);
    if (v4 != null) {
      final a = v4[0];
      final b = v4[1];
      if (a == 127) return true;
      if (a == 10) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
      if (a == 192 && b == 168) return true;
      return false;
    }
    final v6 = _parseIpv6(normalized);
    if (v6 != null) {
      final mapped = _mappedIpv4(v6);
      if (mapped != null) {
        return isPrivateOrLoopbackHost(
          '${mapped[0]}.${mapped[1]}.${mapped[2]}.${mapped[3]}',
        );
      }
      return _isIpv6Loopback(v6);
    }
    return false;
  }

  /// 是否为云元数据、链路本地或保留的特殊地址。
  static bool isMetadataOrLinkLocalHost(String host) {
    final normalized = _normalizeHost(host);
    if (normalized.isEmpty) return false;
    if (_metadataHostNames.contains(normalized)) return true;
    final v4 = _parseIpv4(normalized);
    if (v4 != null) {
      final a = v4[0];
      final b = v4[1];
      if (a == 169 && b == 254) return true;
      if (a == 0) return true;
      if (a == 100 && b == 100 && v4[2] == 100 && v4[3] == 200) return true;
      return false;
    }
    final v6 = _parseIpv6(normalized);
    if (v6 != null) {
      final mapped = _mappedIpv4(v6);
      if (mapped != null) {
        return isMetadataOrLinkLocalHost(
          '${mapped[0]}.${mapped[1]}.${mapped[2]}.${mapped[3]}',
        );
      }
      if ((v6[0] & 0xffc0) == 0xfe80) return true;
      if ((v6[0] & 0xfe00) == 0xfc00) return true;
      if (v6.every((group) => group == 0)) return true;
      return false;
    }
    return false;
  }

  /// 返回 `scheme://host:effectivePort` 形式的源。
  static String originOf(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final hostPart = host.contains(':') ? '[$host]' : host;
    final port = uri.hasPort
        ? uri.port
        : scheme == 'https'
        ? 443
        : scheme == 'http'
        ? 80
        : 0;
    return '$scheme://$hostPart:$port';
  }

  static ({String baseUrl, String? error, String? warning}) _normalizeBase(
    String raw, {
    required bool allowLanHttp,
    required List<String> suffixes,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return (baseUrl: '', error: '请填写服务地址', warning: null);
    }
    Uri? uri;
    try {
      uri = Uri.tryParse(trimmed);
    } catch (_) {
      uri = null;
    }
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return (baseUrl: '', error: '服务地址格式无效', warning: null);
    }
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'https' && scheme != 'http') {
      return (
        baseUrl: '',
        error: '服务地址仅支持 HTTPS（本地自建服务可开启明文 HTTP）',
        warning: null,
      );
    }
    if (uri.userInfo.isNotEmpty) {
      return (baseUrl: '', error: '服务地址不能包含用户名或密码', warning: null);
    }
    if (uri.hasQuery || uri.hasFragment) {
      return (baseUrl: '', error: '服务地址不能包含查询参数或片段', warning: null);
    }
    final host = uri.host.toLowerCase();
    if (isMetadataOrLinkLocalHost(host)) {
      return (baseUrl: '', error: '禁止连接云元数据或链路本地地址', warning: null);
    }
    String? warning;
    if (scheme == 'http') {
      if (!allowLanHttp) {
        return (baseUrl: '', error: '服务地址必须使用 HTTPS', warning: null);
      }
      if (!isPrivateOrLoopbackHost(host)) {
        return (baseUrl: '', error: '不允许通过明文 HTTP 访问公网地址', warning: null);
      }
      warning = _plaintextWarning;
    }

    final int port;
    try {
      port = uri.hasPort
          ? uri.port
          : scheme == 'https'
          ? 443
          : 80;
    } catch (_) {
      return (baseUrl: '', error: '服务地址端口无效', warning: null);
    }
    if (port <= 0 || port > 65535) {
      return (baseUrl: '', error: '服务地址端口无效', warning: null);
    }
    final defaultPort = scheme == 'https' ? 443 : 80;
    final hostPart = host.contains(':') ? '[$host]' : host;
    final portPart = port == defaultPort ? '' : ':$port';

    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    for (final suffix in suffixes) {
      if (path == suffix || path.endsWith(suffix)) {
        path = path.substring(0, path.length - suffix.length);
        while (path.endsWith('/')) {
          path = path.substring(0, path.length - 1);
        }
        break;
      }
    }
    return (
      baseUrl: '$scheme://$hostPart$portPart$path',
      error: null,
      warning: warning,
    );
  }

  static String _normalizeHost(String host) {
    var value = host.trim().toLowerCase();
    if (value.startsWith('[') && value.endsWith(']')) {
      value = value.substring(1, value.length - 1);
    }
    while (value.endsWith('.')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  static List<int>? _parseIpv4(String host) {
    final parts = host.split('.');
    if (parts.length != 4) return null;
    final octets = <int>[];
    for (final part in parts) {
      if (part.isEmpty || part.length > 3) return null;
      final value = int.tryParse(part);
      if (value == null || value < 0 || value > 255) return null;
      if (part.codeUnits.any((unit) => unit < 48 || unit > 57)) return null;
      octets.add(value);
    }
    return octets;
  }

  static List<int>? _parseIpv6(String host) {
    var value = _normalizeHost(host);
    final zoneIndex = value.indexOf('%');
    if (zoneIndex >= 0) value = value.substring(0, zoneIndex);
    if (!value.contains(':')) return null;
    final doubleColon = value.indexOf('::');
    if (doubleColon >= 0 && value.indexOf('::', doubleColon + 2) >= 0) {
      return null;
    }

    List<int>? parseGroups(String part) {
      if (part.isEmpty) return <int>[];
      final segments = part.split(':');
      final groups = <int>[];
      for (var i = 0; i < segments.length; i++) {
        final segment = segments[i];
        if (segment.isEmpty) return null;
        if (segment.contains('.')) {
          if (i != segments.length - 1) return null;
          final v4 = _parseIpv4(segment);
          if (v4 == null) return null;
          groups.add((v4[0] << 8) | v4[1]);
          groups.add((v4[2] << 8) | v4[3]);
        } else {
          if (segment.length > 4) return null;
          final value = int.tryParse(segment, radix: 16);
          if (value == null) return null;
          groups.add(value);
        }
      }
      return groups;
    }

    if (doubleColon >= 0) {
      final head = parseGroups(value.substring(0, doubleColon));
      final tail = parseGroups(value.substring(doubleColon + 2));
      if (head == null || tail == null) return null;
      if (head.length + tail.length > 7) return null;
      final zeros = 8 - head.length - tail.length;
      return [...head, for (var i = 0; i < zeros; i++) 0, ...tail];
    }
    final groups = parseGroups(value);
    if (groups == null || groups.length != 8) return null;
    return groups;
  }

  static List<int>? _mappedIpv4(List<int> groups) {
    if (groups[0] != 0 ||
        groups[1] != 0 ||
        groups[2] != 0 ||
        groups[3] != 0 ||
        groups[4] != 0 ||
        groups[5] != 0xffff) {
      return null;
    }
    return [
      (groups[6] >> 8) & 0xff,
      groups[6] & 0xff,
      (groups[7] >> 8) & 0xff,
      groups[7] & 0xff,
    ];
  }

  static bool _isIpv6Loopback(List<int> groups) {
    for (var i = 0; i < 7; i++) {
      if (groups[i] != 0) return false;
    }
    return groups[7] == 1;
  }
}

/// 最近一次模型能力探测结果，可按地址与模型复用。
class ModelCapabilityCache {
  const ModelCapabilityCache({
    this.baseUrl = '',
    this.modelId = '',
    this.authOk = false,
    this.toolsOk = false,
    this.visionOk = false,
    this.testedAt,
    this.errorSummary,
  });

  final String baseUrl;
  final String modelId;
  final bool authOk;
  final bool toolsOk;
  final bool visionOk;
  final DateTime? testedAt;
  final String? errorSummary;

  bool matches(String baseUrl, String modelId) =>
      _comparableBaseUrl(this.baseUrl) == _comparableBaseUrl(baseUrl) &&
      this.modelId.trim() == modelId.trim();

  ModelCapabilityCache copyWith({
    String? baseUrl,
    String? modelId,
    bool? authOk,
    bool? toolsOk,
    bool? visionOk,
    DateTime? testedAt,
    Object? errorSummary = _unset,
  }) => ModelCapabilityCache(
    baseUrl: baseUrl ?? this.baseUrl,
    modelId: modelId ?? this.modelId,
    authOk: authOk ?? this.authOk,
    toolsOk: toolsOk ?? this.toolsOk,
    visionOk: visionOk ?? this.visionOk,
    testedAt: testedAt ?? this.testedAt,
    errorSummary: identical(errorSummary, _unset)
        ? this.errorSummary
        : errorSummary as String?,
  );

  Map<String, Object?> toJson() => {
    'baseUrl': baseUrl,
    'modelId': modelId,
    'authOk': authOk,
    'toolsOk': toolsOk,
    'visionOk': visionOk,
    'testedAt': testedAt?.toUtc().toIso8601String(),
    'errorSummary': errorSummary,
  };

  factory ModelCapabilityCache.fromJson(Object? raw) {
    if (raw is! Map) return const ModelCapabilityCache();
    final testedRaw = raw['testedAt'];
    return ModelCapabilityCache(
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      modelId: raw['modelId'] is String ? raw['modelId'] as String : '',
      authOk: raw['authOk'] is bool ? raw['authOk'] as bool : false,
      toolsOk: raw['toolsOk'] is bool ? raw['toolsOk'] as bool : false,
      visionOk: raw['visionOk'] is bool ? raw['visionOk'] as bool : false,
      testedAt: testedRaw is String ? DateTime.tryParse(testedRaw)?.toUtc() : null,
      errorSummary: raw['errorSummary'] is String
          ? raw['errorSummary'] as String
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ModelCapabilityCache &&
      other.baseUrl == baseUrl &&
      other.modelId == modelId &&
      other.authOk == authOk &&
      other.toolsOk == toolsOk &&
      other.visionOk == visionOk &&
      other.testedAt == testedAt &&
      other.errorSummary == errorSummary;

  @override
  int get hashCode => Object.hash(
    baseUrl,
    modelId,
    authOk,
    toolsOk,
    visionOk,
    testedAt,
    errorSummary,
  );

  static String _comparableBaseUrl(String value) {
    var trimmed = value.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return trimmed;
    final scheme = uri.scheme.toLowerCase();
    final host = uri.host.toLowerCase();
    final port = uri.hasPort
        ? uri.port
        : scheme == 'https'
        ? 443
        : scheme == 'http'
        ? 80
        : 0;
    return '$scheme://$host:$port${uri.path}';
  }
}
/// 单个对话模型的能力与思考参数配置。
class AiModelProfile {
  const AiModelProfile({
    required this.modelId,
    this.displayName = '',
    this.supportsVision = true,
    this.supportsThinking = false,
    this.reasoningEfforts = const <String>[],
    this.reasoningEffort = '',
    this.contextWindowTokens,
  });

  final String modelId;
  final String displayName;
  final bool supportsVision;
  final bool supportsThinking;

  /// 用户自定义录入的思考强度取值列表，供模型级下拉选择。
  final List<String> reasoningEfforts;

  /// 当前选中的思考强度；空串表示「自动（不传）」，跟随服务端默认。
  final String reasoningEffort;

  /// 单模型上下文上限；null 表示沿用默认值。
  final int? contextWindowTokens;

  static const int defaultContextWindowTokens = 256000;
  static const double defaultCompressThresholdRatio = 0.85;

  int get effectiveContextWindowTokens {
    final configured = contextWindowTokens;
    return configured != null && configured > 0
        ? configured
        : defaultContextWindowTokens;
  }

  int get compressTriggerTokens =>
      (effectiveContextWindowTokens * defaultCompressThresholdRatio).round();

  /// 解析上下文上限输入：支持正整数、带 k/m 后缀的数值，非法输入返回 null。
  static int? parseContextWindowTokens(Object? raw) {
    if (raw is int) return raw > 0 ? raw : null;
    if (raw is num) {
      if (!raw.isFinite || raw <= 0) return null;
      if (raw != raw.roundToDouble()) return null;
      return raw.round();
    }
    if (raw is! String) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match = RegExp(
      r'^(\d+(?:\.\d+)?)\s*([km])?$',
      caseSensitive: false,
    ).firstMatch(trimmed);
    if (match == null) return null;
    final value = double.tryParse(match.group(1)!);
    if (value == null || !value.isFinite || value <= 0) return null;
    final multiplier = switch (match.group(2)?.toLowerCase()) {
      'k' => 1000,
      'm' => 1000000,
      _ => 1,
    };
    final tokens = (value * multiplier).round();
    return tokens > 0 ? tokens : null;
  }

  /// 以 K/M 简洁展示上下文上限，非整千时保留原始数字。
  static String formatContextWindowTokens(int tokens) {
    if (tokens > 0 && tokens % 1000000 == 0) {
      return '${tokens ~/ 1000000}M';
    }
    if (tokens > 0 && tokens % 1000 == 0) {
      return '${tokens ~/ 1000}K';
    }
    return tokens.toString();
  }

  /// 去除首尾空白、过滤空串并保序去重。
  static List<String> normalizeReasoningEfforts(Iterable<String> raw) {
    final result = <String>[];
    final seen = <String>{};
    for (final item in raw) {
      final trimmed = item.trim();
      if (trimmed.isEmpty) continue;
      if (seen.add(trimmed)) result.add(trimmed);
    }
    return result;
  }

  /// 是否需要向 `/chat/completions` 注入思考相关请求字段。
  bool get shouldSendThinkingParam =>
      supportsThinking && reasoningEffort.trim().isNotEmpty;

  AiModelProfile copyWith({
    String? modelId,
    String? displayName,
    bool? supportsVision,
    bool? supportsThinking,
    List<String>? reasoningEfforts,
    String? reasoningEffort,
    int? contextWindowTokens,
    bool clearContextWindowTokens = false,
  }) => AiModelProfile(
    modelId: modelId ?? this.modelId,
    displayName: displayName ?? this.displayName,
    supportsVision: supportsVision ?? this.supportsVision,
    supportsThinking: supportsThinking ?? this.supportsThinking,
    reasoningEfforts: reasoningEfforts ?? this.reasoningEfforts,
    reasoningEffort: reasoningEffort ?? this.reasoningEffort,
    contextWindowTokens: clearContextWindowTokens
        ? null
        : (contextWindowTokens ?? this.contextWindowTokens),
  );

  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'displayName': displayName,
    'supportsVision': supportsVision,
    'supportsThinking': supportsThinking,
    'reasoningEfforts': reasoningEfforts,
    'reasoningEffort': reasoningEffort,
    if (contextWindowTokens != null) 'contextWindowTokens': contextWindowTokens,
  };

  factory AiModelProfile.fromJson(
    Object? raw, {
    String fallbackModelId = '',
  }) {
    if (raw is! Map) {
      return AiModelProfile(modelId: fallbackModelId.trim());
    }
    final rawId = raw['modelId'];
    final id = (rawId is String && rawId.trim().isNotEmpty)
        ? rawId.trim()
        : fallbackModelId.trim();
    final rawEfforts = raw['reasoningEfforts'];
    final efforts = rawEfforts is List
        ? AiModelProfile.normalizeReasoningEfforts(
            rawEfforts.whereType<String>(),
          )
        : <String>[];
    var effort = '';
    // 旧版用 thinkingMode == 'none' 表示不发送，迁移为自动（空串）。
    if (raw['thinkingMode'] == 'none') {
      effort = '';
    } else {
      final rawEffort = raw['reasoningEffort'];
      if (rawEffort is String) {
        final trimmed = rawEffort.trim();
        if (trimmed.isNotEmpty && trimmed != 'auto') {
          effort = trimmed;
          if (!efforts.contains(effort)) efforts.add(effort);
        }
      }
    }
    return AiModelProfile(
      modelId: id,
      displayName: raw['displayName'] is String
          ? (raw['displayName'] as String).trim()
          : '',
      supportsVision: raw['supportsVision'] is bool
          ? raw['supportsVision'] as bool
          : true,
      supportsThinking: raw['supportsThinking'] is bool
          ? raw['supportsThinking'] as bool
          : false,
      reasoningEfforts: List<String>.unmodifiable(efforts),
      reasoningEffort: effort,
      contextWindowTokens: AiModelProfile.parseContextWindowTokens(
        raw['contextWindowTokens'],
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiModelProfile &&
      other.modelId == modelId &&
      other.displayName == displayName &&
      other.supportsVision == supportsVision &&
      other.supportsThinking == supportsThinking &&
      listEquals(other.reasoningEfforts, reasoningEfforts) &&
      other.reasoningEffort == reasoningEffort &&
      other.contextWindowTokens == contextWindowTokens;

  @override
  int get hashCode => Object.hash(
    modelId,
    displayName,
    supportsVision,
    supportsThinking,
    Object.hashAll(reasoningEfforts),
    reasoningEffort,
    contextWindowTokens,
  );
}

/// 对话模型服务配置（不含 API Key）。
class AiChatConfig {
  const AiChatConfig({
    this.enabled = false,
    this.baseUrl = '',
    this.modelId = '',
    this.allowLanHttp = false,
    this.capabilityCache,
    this.modelProfiles = const <String, AiModelProfile>{},
  });

  final bool enabled;
  final String baseUrl;
  final String modelId;
  final bool allowLanHttp;
  final ModelCapabilityCache? capabilityCache;

  /// 按模型 ID 保存的能力与思考参数配置，优先于能力探测缓存。
  final Map<String, AiModelProfile> modelProfiles;

  AiModelProfile? profileFor(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    return modelProfiles[trimmed];
  }

  AiModelProfile? get activeModelProfile => profileFor(modelId);

  /// 当前模型是否允许发送图片：优先模型级配置，其次匹配的能力探测缓存，默认允许。
  bool get effectiveSupportsVision {
    final profile = activeModelProfile;
    if (profile != null) return profile.supportsVision;
    final cache = capabilityCache;
    if (cache != null && cache.matches(baseUrl, modelId)) {
      return cache.visionOk;
    }
    return true;
  }

  /// 当前模型生效的上下文上限；未配置模型时使用默认值。
  int get effectiveContextWindowTokens =>
      activeModelProfile?.effectiveContextWindowTokens ??
      AiModelProfile.defaultContextWindowTokens;

  int get compressTriggerTokens =>
      activeModelProfile?.compressTriggerTokens ??
      (AiModelProfile.defaultContextWindowTokens *
              AiModelProfile.defaultCompressThresholdRatio)
          .round();

  /// 当前模型生效的思考参数配置；未开启思考或不发送参数时返回 null。
  AiModelProfile? get activeThinkingProfile {
    final profile = activeModelProfile;
    if (profile == null || !profile.shouldSendThinkingParam) return null;
    return profile;
  }

  AiChatConfig copyWith({
    bool? enabled,
    String? baseUrl,
    String? modelId,
    bool? allowLanHttp,
    Object? capabilityCache = _unset,
    Map<String, AiModelProfile>? modelProfiles,
  }) => AiChatConfig(
    enabled: enabled ?? this.enabled,
    baseUrl: baseUrl ?? this.baseUrl,
    modelId: modelId ?? this.modelId,
    allowLanHttp: allowLanHttp ?? this.allowLanHttp,
    capabilityCache: identical(capabilityCache, _unset)
        ? this.capabilityCache
        : capabilityCache as ModelCapabilityCache?,
    modelProfiles: modelProfiles ?? this.modelProfiles,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'baseUrl': baseUrl,
    'modelId': modelId,
    'allowLanHttp': allowLanHttp,
    'capabilityCache': capabilityCache?.toJson(),
    'modelProfiles': {
      for (final entry in modelProfiles.entries) entry.key: entry.value.toJson(),
    },
  };

  factory AiChatConfig.fromJson(Object? raw) {
    if (raw is! Map) return const AiChatConfig();
    final parsedProfiles = <String, AiModelProfile>{};
    final rawProfiles = raw['modelProfiles'];
    if (rawProfiles is Map) {
      for (final entry in rawProfiles.entries) {
        final key = entry.key.toString().trim();
        if (key.isEmpty) continue;
        final profile = AiModelProfile.fromJson(
          entry.value,
          fallbackModelId: key,
        );
        if (profile.modelId.isEmpty) continue;
        parsedProfiles[profile.modelId] = profile;
      }
    }
    return AiChatConfig(
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : false,
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      modelId: raw['modelId'] is String ? raw['modelId'] as String : '',
      allowLanHttp: raw['allowLanHttp'] is bool
          ? raw['allowLanHttp'] as bool
          : false,
      capabilityCache: raw['capabilityCache'] is Map
          ? ModelCapabilityCache.fromJson(raw['capabilityCache'])
          : null,
      modelProfiles: parsedProfiles.isEmpty
          ? const <String, AiModelProfile>{}
          : Map<String, AiModelProfile>.unmodifiable(parsedProfiles),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiChatConfig &&
      other.enabled == enabled &&
      other.baseUrl == baseUrl &&
      other.modelId == modelId &&
      other.allowLanHttp == allowLanHttp &&
      other.capabilityCache == capabilityCache &&
      _modelProfilesEqual(other.modelProfiles, modelProfiles);

  @override
  int get hashCode => Object.hash(
    enabled,
    baseUrl,
    modelId,
    allowLanHttp,
    capabilityCache,
    _hashModelProfiles(modelProfiles),
  );

  static bool _modelProfilesEqual(
    Map<String, AiModelProfile> a,
    Map<String, AiModelProfile> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  static int _hashModelProfiles(Map<String, AiModelProfile> profiles) {
    if (profiles.isEmpty) return 0;
    final keys = profiles.keys.toList()..sort();
    return Object.hashAll([
      for (final key in keys) Object.hash(key, profiles[key]),
    ]);
  }
}

/// 生图服务状态。
enum ImageServiceStatus { unconfigured, configured, verified, unavailable }

/// 生图模型服务配置（不含 API Key）。
class AiImageConfig {
  const AiImageConfig({
    this.enabled = false,
    this.baseUrl = '',
    this.modelId = '',
    this.allowLanHttp = false,
    this.status = ImageServiceStatus.unconfigured,
    this.supportsEdits = true,
    this.maxReferenceImages = 4,
    this.maxReferenceFileBytes = 10 * 1024 * 1024,
    this.sendResponseFormat,
    this.supportsTransparentBackground = false,
  });

  final bool enabled;
  final String baseUrl;
  final String modelId;
  final bool allowLanHttp;
  final ImageServiceStatus status;
  final bool supportsEdits;
  final int maxReferenceImages;
  final int maxReferenceFileBytes;
  final bool? sendResponseFormat;
  final bool supportsTransparentBackground;

  /// `sendResponseFormat` 为 null 时按模型前缀自动决定：`gpt-image-*` 不发送。
  bool get effectiveSendResponseFormat {
    final explicit = sendResponseFormat;
    if (explicit != null) return explicit;
    return !modelId.trim().toLowerCase().startsWith('gpt-image-');
  }

  AiImageConfig copyWith({
    bool? enabled,
    String? baseUrl,
    String? modelId,
    bool? allowLanHttp,
    ImageServiceStatus? status,
    bool? supportsEdits,
    int? maxReferenceImages,
    int? maxReferenceFileBytes,
    Object? sendResponseFormat = _unset,
    bool? supportsTransparentBackground,
  }) => AiImageConfig(
    enabled: enabled ?? this.enabled,
    baseUrl: baseUrl ?? this.baseUrl,
    modelId: modelId ?? this.modelId,
    allowLanHttp: allowLanHttp ?? this.allowLanHttp,
    status: status ?? this.status,
    supportsEdits: supportsEdits ?? this.supportsEdits,
    maxReferenceImages: maxReferenceImages ?? this.maxReferenceImages,
    maxReferenceFileBytes: maxReferenceFileBytes ?? this.maxReferenceFileBytes,
    sendResponseFormat: identical(sendResponseFormat, _unset)
        ? this.sendResponseFormat
        : sendResponseFormat as bool?,
    supportsTransparentBackground:
        supportsTransparentBackground ?? this.supportsTransparentBackground,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'baseUrl': baseUrl,
    'modelId': modelId,
    'allowLanHttp': allowLanHttp,
    'status': status.name,
    'supportsEdits': supportsEdits,
    'maxReferenceImages': maxReferenceImages,
    'maxReferenceFileBytes': maxReferenceFileBytes,
    'sendResponseFormat': sendResponseFormat,
    'supportsTransparentBackground': supportsTransparentBackground,
  };

  factory AiImageConfig.fromJson(Object? raw) {
    if (raw is! Map) return const AiImageConfig();
    final statusName = raw['status'];
    final status = ImageServiceStatus.values.firstWhere(
      (value) => value.name == statusName,
      orElse: () => ImageServiceStatus.unconfigured,
    );
    return AiImageConfig(
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : false,
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      modelId: raw['modelId'] is String ? raw['modelId'] as String : '',
      allowLanHttp: raw['allowLanHttp'] is bool
          ? raw['allowLanHttp'] as bool
          : false,
      status: status,
      supportsEdits: raw['supportsEdits'] is bool
          ? raw['supportsEdits'] as bool
          : true,
      maxReferenceImages: raw['maxReferenceImages'] is int
          ? raw['maxReferenceImages'] as int
          : 4,
      maxReferenceFileBytes: raw['maxReferenceFileBytes'] is int
          ? raw['maxReferenceFileBytes'] as int
          : 10 * 1024 * 1024,
      sendResponseFormat: raw['sendResponseFormat'] is bool
          ? raw['sendResponseFormat'] as bool
          : null,
      supportsTransparentBackground:
          raw['supportsTransparentBackground'] is bool
          ? raw['supportsTransparentBackground'] as bool
          : false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiImageConfig &&
      other.enabled == enabled &&
      other.baseUrl == baseUrl &&
      other.modelId == modelId &&
      other.allowLanHttp == allowLanHttp &&
      other.status == status &&
      other.supportsEdits == supportsEdits &&
      other.maxReferenceImages == maxReferenceImages &&
      other.maxReferenceFileBytes == maxReferenceFileBytes &&
      other.sendResponseFormat == sendResponseFormat &&
      other.supportsTransparentBackground == supportsTransparentBackground;

  @override
  int get hashCode => Object.hash(
    enabled,
    baseUrl,
    modelId,
    allowLanHttp,
    status,
    supportsEdits,
    maxReferenceImages,
    maxReferenceFileBytes,
    sendResponseFormat,
    supportsTransparentBackground,
  );
}

/// 编辑器 MCP 服务透出配置。
class McpServerConfig {
  const McpServerConfig({
    this.enabled = false,
    this.allowImageReturn = false,
    this.followFocus = true,
  });

  final bool enabled;
  final bool allowImageReturn;
  final bool followFocus;

  McpServerConfig copyWith({
    bool? enabled,
    bool? allowImageReturn,
    bool? followFocus,
  }) => McpServerConfig(
    enabled: enabled ?? this.enabled,
    allowImageReturn: allowImageReturn ?? this.allowImageReturn,
    followFocus: followFocus ?? this.followFocus,
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'allowImageReturn': allowImageReturn,
    'followFocus': followFocus,
  };

  factory McpServerConfig.fromJson(Object? raw) {
    if (raw is! Map) return const McpServerConfig();
    return McpServerConfig(
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : false,
      allowImageReturn: raw['allowImageReturn'] is bool
          ? raw['allowImageReturn'] as bool
          : false,
      followFocus: raw['followFocus'] is bool
          ? raw['followFocus'] as bool
          : true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is McpServerConfig &&
      other.enabled == enabled &&
      other.allowImageReturn == allowImageReturn &&
      other.followFocus == followFocus;

  @override
  int get hashCode => Object.hash(enabled, allowImageReturn, followFocus);
}

/// 编辑器 AI 完整设置（不含任何 API Key）。
class AiSettings {
  const AiSettings({
    this.chat = const AiChatConfig(),
    this.image = const AiImageConfig(),
    this.mcp = const McpServerConfig(),
    this.configVersion = 0,
  });

  final AiChatConfig chat;
  final AiImageConfig image;
  final McpServerConfig mcp;
  final int configVersion;

  AiSettings copyWith({
    AiChatConfig? chat,
    AiImageConfig? image,
    McpServerConfig? mcp,
    int? configVersion,
  }) => AiSettings(
    chat: chat ?? this.chat,
    image: image ?? this.image,
    mcp: mcp ?? this.mcp,
    configVersion: configVersion ?? this.configVersion,
  );

  Map<String, Object?> toJson() => {
    'configVersion': configVersion,
    'chat': chat.toJson(),
    'image': image.toJson(),
    'mcp': mcp.toJson(),
  };

  factory AiSettings.fromJson(Object? raw) {
    if (raw is! Map) return const AiSettings();
    return AiSettings(
      chat: AiChatConfig.fromJson(raw['chat']),
      image: AiImageConfig.fromJson(raw['image']),
      mcp: McpServerConfig.fromJson(raw['mcp']),
      configVersion: raw['configVersion'] is int
          ? raw['configVersion'] as int
          : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiSettings &&
      other.chat == chat &&
      other.image == image &&
      other.mcp == mcp &&
      other.configVersion == configVersion;

  @override
  int get hashCode => Object.hash(chat, image, mcp, configVersion);
}

const Object _unset = Object();

/// AI 密钥安全存储抽象接口。
abstract class AiSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 基于 `flutter_secure_storage` 的系统安全存储实现。
///
/// macOS 关闭 `usesDataProtectionKeychain` 以兼容无签名 Ad-hoc 构建。
class PlatformAiSecretStore implements AiSecretStore {
  PlatformAiSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? _defaultStorage();

  final FlutterSecureStorage _storage;

  static FlutterSecureStorage _defaultStorage() {
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      return const FlutterSecureStorage(
        mOptions: MacOsOptions(usesDataProtectionKeychain: false),
      );
    }
    return const FlutterSecureStorage();
  }

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// 仅供测试与降级使用的内存密钥存储。
class MemoryAiSecretStore implements AiSecretStore {
  MemoryAiSecretStore({this.failOperations = false});

  final bool failOperations;
  final Map<String, String> values = {};

  void _maybeFail() {
    if (failOperations) throw StateError('安全存储不可用');
  }

  @override
  Future<String?> read(String key) async {
    _maybeFail();
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    _maybeFail();
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _maybeFail();
    values.remove(key);
  }
}

/// AI 设置与密钥持久化管理。
///
/// 非敏感字段写入 [AssetStore]，API Key 仅写入系统安全存储；对话与生图密钥
/// 使用独立键名，绝不互相读取或复用。安全存储不可用时仅在本次运行内存暂存。
class AiSettingsRepository {
  AiSettingsRepository({required this.store, AiSecretStore? secretStore})
    : _secretStore = secretStore ?? PlatformAiSecretStore();

  static const chatApiKeyKey = 'story_editor_ai_chat_api_key_v1';
  static const imageApiKeyKey = 'story_editor_ai_image_api_key_v1';

  final AssetStore store;
  final AiSecretStore _secretStore;

  /// 最近一次密钥操作是否因系统安全存储不可用而降级为仅内存暂存。
  bool usingFallbackMemoryOnly = false;
  String _memoryChatApiKey = '';
  String _memoryImageApiKey = '';
  AiSettings _settings = const AiSettings();

  AiSettings get current => _settings;

  Future<AiSettings> load() => loadSettings();

  Future<AiSettings> loadSettings() async {
    final settings = await _readPersistedSettings();
    var fallback = false;
    try {
      _memoryChatApiKey = await _secretStore.read(chatApiKeyKey) ?? '';
    } catch (_) {
      fallback = true;
    }
    try {
      _memoryImageApiKey = await _secretStore.read(imageApiKeyKey) ?? '';
    } catch (_) {
      fallback = true;
    }
    usingFallbackMemoryOnly = fallback;
    _settings = settings;
    return settings;
  }

  Future<void> saveChatConfig(
    AiChatConfig next, {
    String? newApiKey,
    bool clearApiKey = false,
  }) async {
    final currentSettings = await _readPersistedSettings();
    final oldUrl = _comparisonBaseUrl(
      currentSettings.chat.baseUrl,
      currentSettings.chat.allowLanHttp,
      image: false,
    );
    var nextChat = next;
    final trimmedBase = next.baseUrl.trim();
    final normalized = AiEndpointValidator.normalizeChatBaseUrl(
      trimmedBase,
      allowLanHttp: next.allowLanHttp,
    );
    if (trimmedBase.isEmpty) {
      nextChat = next.copyWith(baseUrl: '');
    } else if (normalized.isValid) {
      nextChat = next.copyWith(baseUrl: normalized.baseUrl);
    } else {
      nextChat = next.copyWith(baseUrl: trimmedBase);
    }
    final newUrl = normalized.isValid
        ? normalized.baseUrl
        : _comparisonBaseUrl(
            nextChat.baseUrl,
            next.allowLanHttp,
            image: false,
          );
    final urlChanged = oldUrl != newUrl;
    if (urlChanged) {
      nextChat = nextChat.copyWith(capabilityCache: null);
    }
    if (clearApiKey) {
      await _deleteSecret(chatApiKeyKey, isChat: true);
    } else if (newApiKey != null) {
      await _writeSecret(chatApiKeyKey, newApiKey, isChat: true);
    } else if (urlChanged) {
      await _deleteSecret(chatApiKeyKey, isChat: true);
    }
    final updated = currentSettings.copyWith(
      chat: nextChat,
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  }

  Future<void> saveImageConfig(
    AiImageConfig next, {
    String? newApiKey,
    bool clearApiKey = false,
  }) async {
    final currentSettings = await _readPersistedSettings();
    final oldUrl = _comparisonBaseUrl(
      currentSettings.image.baseUrl,
      currentSettings.image.allowLanHttp,
      image: true,
    );
    var nextImage = next;
    final trimmedBase = next.baseUrl.trim();
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      trimmedBase,
      allowLanHttp: next.allowLanHttp,
    );
    if (trimmedBase.isEmpty) {
      nextImage = next.copyWith(baseUrl: '');
    } else if (normalized.isValid) {
      nextImage = next.copyWith(baseUrl: normalized.baseUrl);
    } else {
      nextImage = next.copyWith(baseUrl: trimmedBase);
    }
    final newUrl = normalized.isValid
        ? normalized.baseUrl
        : _comparisonBaseUrl(
            nextImage.baseUrl,
            next.allowLanHttp,
            image: true,
          );
    final urlChanged = oldUrl != newUrl;
    if (clearApiKey) {
      await _deleteSecret(imageApiKeyKey, isChat: false);
    } else if (newApiKey != null) {
      await _writeSecret(imageApiKeyKey, newApiKey, isChat: false);
    } else if (urlChanged) {
      await _deleteSecret(imageApiKeyKey, isChat: false);
    }
    final updated = currentSettings.copyWith(
      image: nextImage,
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  }

  Future<void> clearChatConfig() async {
    final currentSettings = await _readPersistedSettings();
    await _deleteSecret(chatApiKeyKey, isChat: true);
    final updated = currentSettings.copyWith(
      chat: const AiChatConfig(),
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  }

  Future<void> clearImageConfig() async {
    final currentSettings = await _readPersistedSettings();
    await _deleteSecret(imageApiKeyKey, isChat: false);
    final updated = currentSettings.copyWith(
      image: const AiImageConfig(),
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  }

  Future<void> saveMcpConfig(McpServerConfig next) async {
    final currentSettings = await _readPersistedSettings();
    final updated = currentSettings.copyWith(
      mcp: next,
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  }

  Future<String> readChatApiKey() async {
    try {
      final value = await _secretStore.read(chatApiKeyKey) ?? '';
      _memoryChatApiKey = value;
      usingFallbackMemoryOnly = false;
      return value;
    } catch (_) {
      usingFallbackMemoryOnly = true;
      return _memoryChatApiKey;
    }
  }

  Future<String> readImageApiKey() async {
    try {
      final value = await _secretStore.read(imageApiKeyKey) ?? '';
      _memoryImageApiKey = value;
      usingFallbackMemoryOnly = false;
      return value;
    } catch (_) {
      usingFallbackMemoryOnly = true;
      return _memoryImageApiKey;
    }
  }

  Future<AiSettings> _readPersistedSettings() async {
    try {
      final raw = await store.readLocalRecord(aiSettingsRecordUri);
      if (raw == null || raw.isEmpty) return const AiSettings();
      return AiSettings.fromJson(jsonDecode(utf8.decode(raw)));
    } catch (_) {
      return const AiSettings();
    }
  }

  Future<void> _writeSettings(AiSettings settings) async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(settings.toJson())));
    await store.writeLocalRecord(aiSettingsRecordUri, bytes);
    _settings = settings;
  }

  Future<void> _writeSecret(
    String key,
    String value, {
    required bool isChat,
  }) async {
    if (isChat) {
      _memoryChatApiKey = value;
    } else {
      _memoryImageApiKey = value;
    }
    if (value.isEmpty) {
      await _deleteSecret(key, isChat: isChat);
      return;
    }
    try {
      await _secretStore.write(key, value);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
  }

  Future<void> _deleteSecret(String key, {required bool isChat}) async {
    if (isChat) {
      _memoryChatApiKey = '';
    } else {
      _memoryImageApiKey = '';
    }
    try {
      await _secretStore.delete(key);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
  }

  static String _comparisonBaseUrl(
    String raw,
    bool allowLanHttp, {
    required bool image,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final result = image
        ? AiEndpointValidator.normalizeImageBaseUrl(
            trimmed,
            allowLanHttp: allowLanHttp,
          )
        : AiEndpointValidator.normalizeChatBaseUrl(
            trimmed,
            allowLanHttp: allowLanHttp,
          );
    if (result.isValid) return result.baseUrl;
    var value = trimmed;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }
}

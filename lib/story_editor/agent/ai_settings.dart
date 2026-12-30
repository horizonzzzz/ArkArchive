import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, listEquals, mapEquals;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 保留编辑器原有的公开名称，记录地址与清理策略由 AssetStore 统一维护。
final Uri aiSettingsRecordUri = AssetStore.aiSettingsRecordUri;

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

/// 对话模型 API 协议类型。
enum ChatApiProtocol {
  openaiCompletions(
    label: 'OpenAI Chat Completions',
    shortLabel: 'Chat Completions',
    defaultBaseUrl: 'https://api.openai.com/v1',
    description: '标准 /chat/completions 接口，兼容绝大多数 OpenAI 兼容网关。',
  ),
  openaiResponses(
    label: 'OpenAI Responses',
    shortLabel: 'Responses',
    defaultBaseUrl: 'https://api.openai.com/v1',
    description: 'OpenAI Responses API，支持原生 reasoning 与更完整的工具事件。',
  ),
  anthropicMessages(
    label: 'Anthropic Messages',
    shortLabel: 'Anthropic',
    defaultBaseUrl: 'https://api.anthropic.com',
    description: 'Anthropic /v1/messages 接口，支持 Claude 思考块与签名。',
  ),
  googleGenerativeAi(
    label: 'Google Generative AI',
    shortLabel: 'Gemini',
    defaultBaseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    description: 'Gemini generateContent 接口，支持思考等级与思考预算。',
  );

  const ChatApiProtocol({
    required this.label,
    required this.shortLabel,
    required this.defaultBaseUrl,
    required this.description,
  });

  final String label;
  final String shortLabel;
  final String defaultBaseUrl;
  final String description;

  static ChatApiProtocol? tryParse(Object? raw) {
    if (raw is! String) return null;
    for (final value in ChatApiProtocol.values) {
      if (value.name == raw) return value;
    }
    return null;
  }
}

/// 鉴权头写入方式；[protocolDefault] 使用各协议默认行为。
enum ChatAuthHeaderMode {
  protocolDefault('协议默认'),
  bearer('Authorization: Bearer'),
  xApiKey('x-api-key'),
  xGoogApiKey('x-goog-api-key');

  const ChatAuthHeaderMode(this.label);
  final String label;

  static ChatAuthHeaderMode fromJson(Object? raw) {
    if (raw is String) {
      for (final value in ChatAuthHeaderMode.values) {
        if (value.name == raw) return value;
      }
    }
    return ChatAuthHeaderMode.protocolDefault;
  }
}

/// 思考参数在请求体中的写入方式。
enum ThinkingWireMode {
  protocolDefault('协议默认'),
  openaiReasoningEffort('reasoning_effort'),
  openaiEnableThinking('enable_thinking'),
  anthropicBudget('Anthropic thinking budget'),
  anthropicAdaptiveEffort('Anthropic adaptive effort'),
  googleThinkingLevel('Gemini thinkingLevel'),
  googleThinkingBudget('Gemini thinkingBudget');

  const ThinkingWireMode(this.label);
  final String label;

  static ThinkingWireMode fromJson(Object? raw) {
    if (raw is String) {
      for (final value in ThinkingWireMode.values) {
        if (value.name == raw) return value;
      }
    }
    return ThinkingWireMode.protocolDefault;
  }
}

/// 单供应商的协议兼容性选项。
class ChatApiCompat {
  const ChatApiCompat({
    this.authHeaderMode = ChatAuthHeaderMode.protocolDefault,
    this.thinkingWireMode = ThinkingWireMode.protocolDefault,
    this.maxOutputTokensField = '',
    this.stripAnthropicDefaultBeta = false,
    this.anthropicVersion = '2023-06-01',
    this.googleApiVersion,
    this.customHeaders = const <String, String>{},
  });

  static const Set<String> blockedHeaderNames = <String>{
    'host',
    'content-length',
    'transfer-encoding',
    'connection',
  };

  final ChatAuthHeaderMode authHeaderMode;
  final ThinkingWireMode thinkingWireMode;

  /// 自定义最大输出字段名；空串表示按协议默认。
  final String maxOutputTokensField;

  /// Anthropic SDK 默认会附带一组 beta 头，开启后由拦截器移除。
  final bool stripAnthropicDefaultBeta;
  final String anthropicVersion;

  /// Gemini API 版本（v1beta / v1）；null 表示使用协议默认。
  final String? googleApiVersion;
  final Map<String, String> customHeaders;

  /// 过滤掉会破坏 HTTP 传输或越权的危险头。
  static Map<String, String> sanitizeHeaders(Map<String, String> raw) {
    if (raw.isEmpty) return const <String, String>{};
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) continue;
      if (blockedHeaderNames.contains(key.toLowerCase())) continue;
      result[key] = entry.value.trim();
    }
    return Map<String, String>.unmodifiable(result);
  }

  Map<String, String> get effectiveCustomHeaders =>
      sanitizeHeaders(customHeaders);

  ChatApiCompat copyWith({
    ChatAuthHeaderMode? authHeaderMode,
    ThinkingWireMode? thinkingWireMode,
    String? maxOutputTokensField,
    bool? stripAnthropicDefaultBeta,
    String? anthropicVersion,
    Object? googleApiVersion = _unset,
    Map<String, String>? customHeaders,
  }) => ChatApiCompat(
    authHeaderMode: authHeaderMode ?? this.authHeaderMode,
    thinkingWireMode: thinkingWireMode ?? this.thinkingWireMode,
    maxOutputTokensField: maxOutputTokensField ?? this.maxOutputTokensField,
    stripAnthropicDefaultBeta:
        stripAnthropicDefaultBeta ?? this.stripAnthropicDefaultBeta,
    anthropicVersion: anthropicVersion ?? this.anthropicVersion,
    googleApiVersion: identical(googleApiVersion, _unset)
        ? this.googleApiVersion
        : googleApiVersion as String?,
    customHeaders: customHeaders ?? this.customHeaders,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'authHeaderMode': authHeaderMode.name,
    'thinkingWireMode': thinkingWireMode.name,
    'maxOutputTokensField': maxOutputTokensField,
    'stripAnthropicDefaultBeta': stripAnthropicDefaultBeta,
    'anthropicVersion': anthropicVersion,
    if (googleApiVersion != null) 'googleApiVersion': googleApiVersion,
    'customHeaders': effectiveCustomHeaders,
  };

  factory ChatApiCompat.fromJson(Object? raw) {
    if (raw is! Map) return const ChatApiCompat();
    final rawVersion = raw['anthropicVersion'];
    final rawGoogleVersion = raw['googleApiVersion'];
    final rawField = raw['maxOutputTokensField'];
    final rawHeaders = raw['customHeaders'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      for (final entry in rawHeaders.entries) {
        if (entry.value is String) {
          headers[entry.key.toString()] = entry.value as String;
        }
      }
    }
    return ChatApiCompat(
      authHeaderMode: ChatAuthHeaderMode.fromJson(raw['authHeaderMode']),
      thinkingWireMode: ThinkingWireMode.fromJson(raw['thinkingWireMode']),
      maxOutputTokensField: rawField is String ? rawField.trim() : '',
      stripAnthropicDefaultBeta: raw['stripAnthropicDefaultBeta'] is bool
          ? raw['stripAnthropicDefaultBeta'] as bool
          : false,
      anthropicVersion: rawVersion is String && rawVersion.trim().isNotEmpty
          ? rawVersion.trim()
          : '2023-06-01',
      googleApiVersion:
          rawGoogleVersion is String && rawGoogleVersion.trim().isNotEmpty
          ? rawGoogleVersion.trim()
          : null,
      customHeaders: sanitizeHeaders(headers),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ChatApiCompat &&
      other.authHeaderMode == authHeaderMode &&
      other.thinkingWireMode == thinkingWireMode &&
      other.maxOutputTokensField == maxOutputTokensField &&
      other.stripAnthropicDefaultBeta == stripAnthropicDefaultBeta &&
      other.anthropicVersion == anthropicVersion &&
      other.googleApiVersion == googleApiVersion &&
      _stringMapEquals(other.effectiveCustomHeaders, effectiveCustomHeaders);

  @override
  int get hashCode => Object.hash(
    authHeaderMode,
    thinkingWireMode,
    maxOutputTokensField,
    stripAnthropicDefaultBeta,
    anthropicVersion,
    googleApiVersion,
    _stringMapHash(effectiveCustomHeaders),
  );

  static bool _stringMapEquals(Map<String, String> a, Map<String, String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final entry in a.entries) {
      if (b[entry.key] != entry.value) return false;
    }
    return true;
  }

  static int _stringMapHash(Map<String, String> map) {
    if (map.isEmpty) return 0;
    final keys = map.keys.toList()..sort();
    return Object.hashAll([for (final key in keys) Object.hash(key, map[key])]);
  }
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

  /// 按对话协议规范化服务地址、实际请求地址与模型列表地址。
  static EndpointValidationResult normalizeChatBaseUrlForProtocol(
    String raw, {
    required ChatApiProtocol protocol,
    bool allowLanHttp = false,
    ChatApiCompat compat = const ChatApiCompat(),
  }) {
    switch (protocol) {
      case ChatApiProtocol.openaiCompletions:
        final normalized = _normalizeBase(
          raw,
          allowLanHttp: allowLanHttp,
          suffixes: const ['/chat/completions'],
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
      case ChatApiProtocol.openaiResponses:
        final normalized = _normalizeBase(
          raw,
          allowLanHttp: allowLanHttp,
          suffixes: const ['/responses'],
        );
        if (normalized.error != null) {
          return EndpointValidationResult.invalid(normalized.error);
        }
        final base = normalized.baseUrl;
        return EndpointValidationResult.valid(
          baseUrl: base,
          plaintextWarning: normalized.warning,
          actualRequestUrl: '$base/responses',
          modelsUrl: '$base/models',
        );
      case ChatApiProtocol.anthropicMessages:
        final normalized = _normalizeBase(
          raw,
          allowLanHttp: allowLanHttp,
          suffixes: const ['/v1/messages', '/messages'],
        );
        if (normalized.error != null) {
          return EndpointValidationResult.invalid(normalized.error);
        }
        // Anthropic SDK 会自行拼接 /v1/messages，baseUrl 绝不能保留末尾 /v1。
        final base = _stripTrailingV1(normalized.baseUrl);
        return EndpointValidationResult.valid(
          baseUrl: base,
          plaintextWarning: normalized.warning,
          actualRequestUrl: '$base/v1/messages',
          modelsUrl: '$base/v1/models',
        );
      case ChatApiProtocol.googleGenerativeAi:
        final normalized = _normalizeBase(
          raw,
          allowLanHttp: allowLanHttp,
          suffixes: const [':streamGenerateContent', ':generateContent'],
        );
        if (normalized.error != null) {
          return EndpointValidationResult.invalid(normalized.error);
        }
        final base = _normalizeGoogleBase(
          normalized.baseUrl,
          compat.googleApiVersion,
        );
        return EndpointValidationResult.valid(
          baseUrl: base,
          plaintextWarning: normalized.warning,
          actualRequestUrl: '$base/models/{model}:streamGenerateContent',
          modelsUrl: '$base/models',
        );
    }
  }

  static String _stripTrailingV1(String baseUrl) {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) return baseUrl;
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path == '/v1' || path.endsWith('/v1')) {
      path = path.substring(0, path.length - 3);
      while (path.endsWith('/')) {
        path = path.substring(0, path.length - 1);
      }
    }
    return uri.replace(path: path).toString();
  }

  static String _normalizeGoogleBase(String baseUrl, String? apiVersion) {
    final uri = Uri.tryParse(baseUrl);
    if (uri == null) return baseUrl;
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    // 按路径段匹配 /models 及其后的模型名与动作后缀，避免误伤含 models 的代理前缀。
    final modelsMatch = RegExp(r'/models(?:/|$)').firstMatch(path);
    if (modelsMatch != null) {
      path = path.substring(0, modelsMatch.start);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final hasVersion =
        path == '/v1' ||
        path == '/v1beta' ||
        path.endsWith('/v1') ||
        path.endsWith('/v1beta');
    if (!hasVersion) {
      final rawVersion = apiVersion?.trim() ?? '';
      final version = rawVersion.isEmpty
          ? 'v1beta'
          : rawVersion.replaceAll(RegExp(r'^/+|/+$'), '');
      path = '$path/$version';
    }
    return uri.replace(path: path).toString();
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
    this.protocol,
    this.authOk = false,
    this.toolsOk = false,
    this.visionOk = false,
    this.testedAt,
    this.errorSummary,
  });

  final String baseUrl;
  final String modelId;
  final ChatApiProtocol? protocol;
  final bool authOk;
  final bool toolsOk;
  final bool visionOk;
  final DateTime? testedAt;
  final String? errorSummary;

  bool matches(String baseUrl, String modelId) =>
      _comparableBaseUrl(this.baseUrl) == _comparableBaseUrl(baseUrl) &&
      this.modelId.trim() == modelId.trim();

  /// 同时核对协议；旧缓存未记录协议时保持兼容。
  bool matchesProvider(
    String baseUrl,
    String modelId, {
    ChatApiProtocol? protocol,
  }) {
    if (!matches(baseUrl, modelId)) return false;
    if (this.protocol != null &&
        protocol != null &&
        this.protocol != protocol) {
      return false;
    }
    return true;
  }

  ModelCapabilityCache copyWith({
    String? baseUrl,
    ChatApiProtocol? protocol,
    String? modelId,
    bool? authOk,
    bool? toolsOk,
    bool? visionOk,
    DateTime? testedAt,
    Object? errorSummary = _unset,
  }) => ModelCapabilityCache(
    baseUrl: baseUrl ?? this.baseUrl,
    modelId: modelId ?? this.modelId,
    protocol: protocol ?? this.protocol,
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
    if (protocol != null) 'protocol': protocol!.name,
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
      protocol: ChatApiProtocol.tryParse(raw['protocol']),
      authOk: raw['authOk'] is bool ? raw['authOk'] as bool : false,
      toolsOk: raw['toolsOk'] is bool ? raw['toolsOk'] as bool : false,
      visionOk: raw['visionOk'] is bool ? raw['visionOk'] as bool : false,
      testedAt: testedRaw is String
          ? DateTime.tryParse(testedRaw)?.toUtc()
          : null,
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
      other.protocol == protocol &&
      other.authOk == authOk &&
      other.toolsOk == toolsOk &&
      other.visionOk == visionOk &&
      other.testedAt == testedAt &&
      other.errorSummary == errorSummary;

  @override
  int get hashCode => Object.hash(
    baseUrl,
    modelId,
    protocol,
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
    this.thinkingBudgetTokens,
    this.maxOutputTokens,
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

  /// 思考预算 Token（Anthropic / Gemini 2.5）；null 表示使用协议默认。
  final int? thinkingBudgetTokens;

  /// 单次请求最大输出 Token；null 表示沿用协议默认。
  final int? maxOutputTokens;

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
      supportsThinking &&
      (reasoningEffort.trim().isNotEmpty || thinkingBudgetTokens != null);

  AiModelProfile copyWith({
    String? modelId,
    String? displayName,
    bool? supportsVision,
    bool? supportsThinking,
    List<String>? reasoningEfforts,
    String? reasoningEffort,
    int? contextWindowTokens,
    bool clearContextWindowTokens = false,
    int? thinkingBudgetTokens,
    bool clearThinkingBudgetTokens = false,
    int? maxOutputTokens,
    bool clearMaxOutputTokens = false,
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
    thinkingBudgetTokens: clearThinkingBudgetTokens
        ? null
        : (thinkingBudgetTokens ?? this.thinkingBudgetTokens),
    maxOutputTokens: clearMaxOutputTokens
        ? null
        : (maxOutputTokens ?? this.maxOutputTokens),
  );
  Map<String, Object?> toJson() => {
    'modelId': modelId,
    'displayName': displayName,
    'supportsVision': supportsVision,
    'supportsThinking': supportsThinking,
    'reasoningEfforts': reasoningEfforts,
    'reasoningEffort': reasoningEffort,
    if (contextWindowTokens != null) 'contextWindowTokens': contextWindowTokens,
    if (thinkingBudgetTokens != null)
      'thinkingBudgetTokens': thinkingBudgetTokens,
    if (maxOutputTokens != null) 'maxOutputTokens': maxOutputTokens,
  };

  factory AiModelProfile.fromJson(Object? raw, {String fallbackModelId = ''}) {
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
    final rawEffort = raw['reasoningEffort'];
    if (rawEffort is String) {
      final trimmed = rawEffort.trim();
      if (trimmed.isNotEmpty) {
        effort = trimmed;
        if (!efforts.contains(effort)) efforts.add(effort);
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
      thinkingBudgetTokens:
          raw['thinkingBudgetTokens'] is int &&
              (raw['thinkingBudgetTokens'] as int) >= -1
          ? raw['thinkingBudgetTokens'] as int
          : null,
      maxOutputTokens:
          raw['maxOutputTokens'] is int && (raw['maxOutputTokens'] as int) > 0
          ? raw['maxOutputTokens'] as int
          : null,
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
      other.contextWindowTokens == contextWindowTokens &&
      other.thinkingBudgetTokens == thinkingBudgetTokens &&
      other.maxOutputTokens == maxOutputTokens;

  @override
  int get hashCode => Object.hash(
    modelId,
    displayName,
    supportsVision,
    supportsThinking,
    Object.hashAll(reasoningEfforts),
    reasoningEffort,
    contextWindowTokens,
    thinkingBudgetTokens,
    maxOutputTokens,
  );
}

Map<String, AiModelProfile> _parseModelProfilesMap(Object? raw) {
  final parsed = <String, AiModelProfile>{};
  if (raw is! Map) return const <String, AiModelProfile>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString().trim();
    if (key.isEmpty) continue;
    final profile = AiModelProfile.fromJson(entry.value, fallbackModelId: key);
    if (profile.modelId.isEmpty) continue;
    parsed[profile.modelId] = profile;
  }
  return parsed.isEmpty
      ? const <String, AiModelProfile>{}
      : Map<String, AiModelProfile>.unmodifiable(parsed);
}

bool _modelProfilesEqual(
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

int _hashModelProfiles(Map<String, AiModelProfile> profiles) {
  if (profiles.isEmpty) return 0;
  final keys = profiles.keys.toList()..sort();
  return Object.hashAll([
    for (final key in keys) Object.hash(key, profiles[key]),
  ]);
}

/// 单个对话供应商配置（不含 API Key）。
class AiChatProviderProfile {
  const AiChatProviderProfile({
    required this.id,
    this.name = '',
    this.protocol = ChatApiProtocol.openaiCompletions,
    this.presetId = '',
    this.baseUrl = '',
    this.allowLanHttp = false,
    this.activeModelId = '',
    this.modelProfiles = const <String, AiModelProfile>{},
    this.compat = const ChatApiCompat(),
    this.capabilityCache,
    this.lastLatencyMs,
    this.sortOrder = 0,
  });

  final String id;
  final String name;
  final ChatApiProtocol protocol;
  final String presetId;
  final String baseUrl;
  final bool allowLanHttp;
  final String activeModelId;
  final Map<String, AiModelProfile> modelProfiles;
  final ChatApiCompat compat;
  final ModelCapabilityCache? capabilityCache;
  final int? lastLatencyMs;
  final int sortOrder;

  String get displayName =>
      name.trim().isEmpty ? protocol.shortLabel : name.trim();

  AiModelProfile? profileFor(String modelId) {
    final trimmed = modelId.trim();
    if (trimmed.isEmpty) return null;
    return modelProfiles[trimmed];
  }

  AiModelProfile? get activeModelProfile => profileFor(activeModelId);

  bool get effectiveSupportsVision {
    final profile = activeModelProfile;
    if (profile != null) return profile.supportsVision;
    final cache = capabilityCache;
    if (cache != null &&
        cache.matchesProvider(baseUrl, activeModelId, protocol: protocol)) {
      return cache.visionOk;
    }
    return true;
  }

  int get effectiveContextWindowTokens =>
      activeModelProfile?.effectiveContextWindowTokens ??
      AiModelProfile.defaultContextWindowTokens;

  int get compressTriggerTokens =>
      activeModelProfile?.compressTriggerTokens ??
      (AiModelProfile.defaultContextWindowTokens *
              AiModelProfile.defaultCompressThresholdRatio)
          .round();

  AiModelProfile? get activeThinkingProfile {
    final profile = activeModelProfile;
    if (profile == null || !profile.shouldSendThinkingParam) return null;
    return profile;
  }

  AiChatProviderProfile copyWith({
    String? id,
    String? name,
    ChatApiProtocol? protocol,
    String? presetId,
    String? baseUrl,
    bool? allowLanHttp,
    String? activeModelId,
    Map<String, AiModelProfile>? modelProfiles,
    ChatApiCompat? compat,
    Object? capabilityCache = _unset,
    Object? lastLatencyMs = _unset,
    int? sortOrder,
  }) => AiChatProviderProfile(
    id: id ?? this.id,
    name: name ?? this.name,
    protocol: protocol ?? this.protocol,
    presetId: presetId ?? this.presetId,
    baseUrl: baseUrl ?? this.baseUrl,
    allowLanHttp: allowLanHttp ?? this.allowLanHttp,
    activeModelId: activeModelId ?? this.activeModelId,
    modelProfiles: modelProfiles ?? this.modelProfiles,
    compat: compat ?? this.compat,
    capabilityCache: identical(capabilityCache, _unset)
        ? this.capabilityCache
        : capabilityCache as ModelCapabilityCache?,
    lastLatencyMs: identical(lastLatencyMs, _unset)
        ? this.lastLatencyMs
        : lastLatencyMs as int?,
    sortOrder: sortOrder ?? this.sortOrder,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'protocol': protocol.name,
    'presetId': presetId,
    'baseUrl': baseUrl,
    'allowLanHttp': allowLanHttp,
    'activeModelId': activeModelId,
    'modelProfiles': {
      for (final entry in modelProfiles.entries)
        entry.key: entry.value.toJson(),
    },
    'compat': compat.toJson(),
    'capabilityCache': capabilityCache?.toJson(),
    if (lastLatencyMs != null) 'lastLatencyMs': lastLatencyMs,
    'sortOrder': sortOrder,
  };

  factory AiChatProviderProfile.fromJson(Object? raw) {
    if (raw is! Map) {
      return const AiChatProviderProfile(id: '');
    }
    final rawId = raw['id'];
    return AiChatProviderProfile(
      id: rawId is String ? rawId.trim() : '',
      name: raw['name'] is String ? (raw['name'] as String).trim() : '',
      protocol:
          ChatApiProtocol.tryParse(raw['protocol']) ??
          ChatApiProtocol.openaiCompletions,
      presetId: raw['presetId'] is String
          ? (raw['presetId'] as String).trim()
          : '',
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      allowLanHttp: raw['allowLanHttp'] is bool
          ? raw['allowLanHttp'] as bool
          : false,
      activeModelId: raw['activeModelId'] is String
          ? (raw['activeModelId'] as String).trim()
          : '',
      modelProfiles: _parseModelProfilesMap(raw['modelProfiles']),
      compat: ChatApiCompat.fromJson(raw['compat']),
      capabilityCache: raw['capabilityCache'] is Map
          ? ModelCapabilityCache.fromJson(raw['capabilityCache'])
          : null,
      lastLatencyMs: raw['lastLatencyMs'] is int
          ? raw['lastLatencyMs'] as int
          : null,
      sortOrder: raw['sortOrder'] is int ? raw['sortOrder'] as int : 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiChatProviderProfile &&
      other.id == id &&
      other.name == name &&
      other.protocol == protocol &&
      other.presetId == presetId &&
      other.baseUrl == baseUrl &&
      other.allowLanHttp == allowLanHttp &&
      other.activeModelId == activeModelId &&
      _modelProfilesEqual(other.modelProfiles, modelProfiles) &&
      other.compat == compat &&
      other.capabilityCache == capabilityCache &&
      other.lastLatencyMs == lastLatencyMs &&
      other.sortOrder == sortOrder;

  @override
  int get hashCode => Object.hash(
    id,
    name,
    protocol,
    presetId,
    baseUrl,
    allowLanHttp,
    activeModelId,
    _hashModelProfiles(modelProfiles),
    compat,
    capabilityCache,
    lastLatencyMs,
    sortOrder,
  );
}

/// 对话模型服务配置（不含 API Key）。
///
/// 以 [providers] 与 [activeProviderId] 为唯一数据源；只读 getter 代理到
/// 当前激活供应商，保证既有 UI 与测试无需修改即可工作。
class AiChatConfig {
  const AiChatConfig({
    this.enabled = false,
    this.activeProviderId = '',
    this.providers = const <AiChatProviderProfile>[],
  });

  final bool enabled;
  final String activeProviderId;
  final List<AiChatProviderProfile> providers;

  List<AiChatProviderProfile> get effectiveProviders => providers;

  AiChatProviderProfile? providerById(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return null;
    for (final provider in providers) {
      if (provider.id == trimmed) return provider;
    }
    return null;
  }

  AiChatProviderProfile get activeProvider {
    if (providers.isEmpty) {
      return const AiChatProviderProfile(id: '', name: '', baseUrl: '');
    }
    final activeId = activeProviderId.trim();
    if (activeId.isNotEmpty) {
      for (final provider in providers) {
        if (provider.id == activeId) return provider;
      }
    }
    return providers.first;
  }

  String get baseUrl => activeProvider.baseUrl;
  String get modelId => activeProvider.activeModelId;
  bool get allowLanHttp => activeProvider.allowLanHttp;
  ModelCapabilityCache? get capabilityCache => activeProvider.capabilityCache;
  Map<String, AiModelProfile> get modelProfiles => activeProvider.modelProfiles;

  AiModelProfile? profileFor(String id) => activeProvider.profileFor(id);

  AiModelProfile? get activeModelProfile => activeProvider.activeModelProfile;

  /// 当前模型是否允许发送图片：优先模型级配置，其次匹配的能力探测缓存，默认允许。
  bool get effectiveSupportsVision => activeProvider.effectiveSupportsVision;

  /// 当前模型生效的上下文上限；未配置模型时使用默认值。
  int get effectiveContextWindowTokens =>
      activeProvider.effectiveContextWindowTokens;

  int get compressTriggerTokens => activeProvider.compressTriggerTokens;

  /// 当前模型生效的思考参数配置；未开启思考或不发送参数时返回 null。
  AiModelProfile? get activeThinkingProfile =>
      activeProvider.activeThinkingProfile;

  AiChatConfig withUpsertedProvider(AiChatProviderProfile provider) {
    final list = List<AiChatProviderProfile>.from(providers);
    final index = list.indexWhere((item) => item.id == provider.id);
    if (index >= 0) {
      list[index] = provider;
    } else {
      list.add(provider);
    }
    final nextActive = activeProviderId.trim().isNotEmpty
        ? activeProviderId
        : provider.id;
    return AiChatConfig(
      enabled: enabled,
      activeProviderId: nextActive,
      providers: List<AiChatProviderProfile>.unmodifiable(list),
    );
  }

  AiChatConfig withoutProvider(String providerId) {
    final list = providers
        .where((provider) => provider.id != providerId)
        .toList(growable: false);
    if (list.isEmpty) {
      return AiChatConfig(enabled: enabled);
    }
    final nextActive =
        activeProviderId == providerId || activeProviderId.isEmpty
        ? list.first.id
        : activeProviderId;
    return AiChatConfig(
      enabled: enabled,
      activeProviderId: nextActive,
      providers: List<AiChatProviderProfile>.unmodifiable(list),
    );
  }

  AiChatConfig withActiveProvider(String providerId) {
    final normalized = providerId.trim();
    if (normalized.isEmpty) return this;
    if (!providers.any((provider) => provider.id == normalized)) return this;
    return AiChatConfig(
      enabled: enabled,
      activeProviderId: normalized,
      providers: providers,
    );
  }

  AiChatConfig copyWith({
    bool? enabled,
    String? activeProviderId,
    List<AiChatProviderProfile>? providers,
  }) => AiChatConfig(
    enabled: enabled ?? this.enabled,
    activeProviderId: activeProviderId ?? this.activeProviderId,
    providers: providers == null
        ? this.providers
        : List<AiChatProviderProfile>.unmodifiable(providers),
  );

  Map<String, Object?> toJson() {
    final active = activeProvider;
    return <String, Object?>{
      'enabled': enabled,
      'activeProviderId': active.id,
      'providers': providers.map((provider) => provider.toJson()).toList(),
    };
  }

  factory AiChatConfig.fromJson(Object? raw) {
    if (raw is! Map) return const AiChatConfig();
    final rawProviders = raw['providers'];
    final parsedProviders = <AiChatProviderProfile>[];
    if (rawProviders is List) {
      for (final item in rawProviders) {
        final provider = AiChatProviderProfile.fromJson(item);
        if (provider.id.isEmpty) continue;
        parsedProviders.add(provider);
      }
    }
    final enabled = raw['enabled'] is bool ? raw['enabled'] as bool : false;
    if (parsedProviders.isNotEmpty) {
      final rawActive = raw['activeProviderId'];
      var activeId = rawActive is String ? rawActive.trim() : '';
      if (activeId.isEmpty ||
          !parsedProviders.any((provider) => provider.id == activeId)) {
        activeId = parsedProviders.first.id;
      }
      return AiChatConfig(
        enabled: enabled,
        activeProviderId: activeId,
        providers: List<AiChatProviderProfile>.unmodifiable(parsedProviders),
      );
    }
    return AiChatConfig(enabled: enabled);
  }

  @override
  bool operator ==(Object other) {
    if (other is! AiChatConfig) return false;
    if (other.enabled != enabled) return false;
    if (other.activeProvider.id != activeProvider.id) return false;
    final a = providers;
    final b = other.providers;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(enabled, activeProvider.id, Object.hashAll(providers));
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

/// 单个作品的桌面 MCP 授权配置。
class AiMcpProjectGrantConfig {
  const AiMcpProjectGrantConfig({
    required this.projectId,
    this.canWrite = true,
  });

  final String projectId;
  final bool canWrite;

  AiMcpProjectGrantConfig copyWith({String? projectId, bool? canWrite}) =>
      AiMcpProjectGrantConfig(
        projectId: projectId ?? this.projectId,
        canWrite: canWrite ?? this.canWrite,
      );

  Map<String, Object?> toJson() => {
    'projectId': projectId,
    'canWrite': canWrite,
  };

  factory AiMcpProjectGrantConfig.fromJson(
    Object? raw, {
    String? fallbackProjectId,
  }) {
    if (raw is! Map) {
      return AiMcpProjectGrantConfig(
        projectId: (fallbackProjectId ?? '').trim(),
      );
    }
    final rawId = raw['projectId'];
    final id = rawId is String && rawId.trim().isNotEmpty
        ? rawId.trim()
        : (fallbackProjectId ?? '').trim();
    final hasCanWrite = raw.containsKey('canWrite');
    final rawCanWrite = raw['canWrite'];
    // 字段明确缺失时按默认可写处理；若字段存在但类型损坏则 fail-closed 降级为只读。
    final canWrite = !hasCanWrite
        ? true
        : (rawCanWrite is bool ? rawCanWrite : false);
    return AiMcpProjectGrantConfig(projectId: id, canWrite: canWrite);
  }

  @override
  bool operator ==(Object other) =>
      other is AiMcpProjectGrantConfig &&
      other.projectId == projectId &&
      other.canWrite == canWrite;

  @override
  int get hashCode => Object.hash(projectId, canWrite);
}

/// 桌面 MCP 服务配置（不含任何令牌，令牌单独存放在安全存储）。
class AiMcpConfig {
  const AiMcpConfig({
    this.enabled = false,
    this.port = defaultPort,
    this.followFocus = true,
    this.allowImageReturn = true,
    this.authorizedProjects = const {},
    this.allowedImportDirs = const [],
  });

  static const int defaultPort = 38471;

  /// 0 表示自动选择可用端口；其余必须位于 1024..65535。
  static bool isValidPort(int port) =>
      port == 0 || (port >= 1024 && port <= 65535);

  final bool enabled;
  final int port;
  final bool followFocus;
  final bool allowImageReturn;
  final Map<String, AiMcpProjectGrantConfig> authorizedProjects;
  final List<String> allowedImportDirs;

  static List<String> _normalizeImportDirs(Iterable<String> raw) {
    final result = <String>[];
    for (final dir in raw) {
      final trimmed = dir.trim();
      if (trimmed.isEmpty || result.contains(trimmed)) continue;
      result.add(trimmed);
    }
    return List<String>.unmodifiable(result);
  }

  bool isProjectAuthorized(String projectId) =>
      authorizedProjects.containsKey(projectId.trim());

  bool isProjectWritable(String projectId) =>
      authorizedProjects[projectId.trim()]?.canWrite ?? false;

  AiMcpConfig withProjectGrant(String projectId, {bool canWrite = true}) {
    final id = projectId.trim();
    if (id.isEmpty) return this;
    final next = Map<String, AiMcpProjectGrantConfig>.of(authorizedProjects);
    next[id] = AiMcpProjectGrantConfig(projectId: id, canWrite: canWrite);
    return copyWith(
      authorizedProjects: Map<String, AiMcpProjectGrantConfig>.unmodifiable(
        next,
      ),
    );
  }

  AiMcpConfig withoutProjectGrant(String projectId) {
    final id = projectId.trim();
    if (!authorizedProjects.containsKey(id)) return this;
    final next = Map<String, AiMcpProjectGrantConfig>.of(authorizedProjects)
      ..remove(id);
    return copyWith(
      authorizedProjects: Map<String, AiMcpProjectGrantConfig>.unmodifiable(
        next,
      ),
    );
  }

  AiMcpConfig copyWith({
    bool? enabled,
    int? port,
    bool? followFocus,
    bool? allowImageReturn,
    Map<String, AiMcpProjectGrantConfig>? authorizedProjects,
    List<String>? allowedImportDirs,
  }) => AiMcpConfig(
    enabled: enabled ?? this.enabled,
    port: port ?? this.port,
    followFocus: followFocus ?? this.followFocus,
    allowImageReturn: allowImageReturn ?? this.allowImageReturn,
    authorizedProjects: Map<String, AiMcpProjectGrantConfig>.unmodifiable(
      authorizedProjects ?? this.authorizedProjects,
    ),
    allowedImportDirs: _normalizeImportDirs(
      allowedImportDirs ?? this.allowedImportDirs,
    ),
  );

  Map<String, Object?> toJson() => {
    'enabled': enabled,
    'port': port,
    'followFocus': followFocus,
    'allowImageReturn': allowImageReturn,
    'authorizedProjects': {
      for (final entry in authorizedProjects.entries)
        entry.key: entry.value.toJson(),
    },
    'allowedImportDirs': allowedImportDirs,
  };

  factory AiMcpConfig.fromJson(Object? raw) {
    if (raw is! Map) return const AiMcpConfig();
    final rawPort = raw['port'];
    final port = rawPort is int && isValidPort(rawPort) ? rawPort : defaultPort;
    final grants = <String, AiMcpProjectGrantConfig>{};
    final rawProjects = raw['authorizedProjects'];
    if (rawProjects is Map) {
      for (final entry in rawProjects.entries) {
        final id = entry.key is String ? (entry.key as String).trim() : '';
        if (id.isEmpty) continue;
        final value = entry.value;
        final bool canWrite;
        if (value is AiMcpProjectGrantConfig) {
          canWrite = value.canWrite;
        } else if (value is Map) {
          canWrite = AiMcpProjectGrantConfig.fromJson(
            value,
            fallbackProjectId: id,
          ).canWrite;
        } else if (value is bool) {
          canWrite = value;
        } else {
          // 损坏或未知类型的授权条目直接跳过，绝不 fail-open 授予写权限。
          continue;
        }
        grants[id] = AiMcpProjectGrantConfig(projectId: id, canWrite: canWrite);
      }
    }
    final rawDirs = raw['allowedImportDirs'];
    final dirs = rawDirs is List
        ? _normalizeImportDirs(rawDirs.whereType<String>())
        : const <String>[];
    return AiMcpConfig(
      enabled: raw['enabled'] is bool ? raw['enabled'] as bool : false,
      port: port,
      followFocus: raw['followFocus'] is bool
          ? raw['followFocus'] as bool
          : true,
      allowImageReturn: raw['allowImageReturn'] is bool
          ? raw['allowImageReturn'] as bool
          : true,
      authorizedProjects: Map<String, AiMcpProjectGrantConfig>.unmodifiable(
        grants,
      ),
      allowedImportDirs: dirs,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AiMcpConfig &&
      other.enabled == enabled &&
      other.port == port &&
      other.followFocus == followFocus &&
      other.allowImageReturn == allowImageReturn &&
      mapEquals(other.authorizedProjects, authorizedProjects) &&
      listEquals(other.allowedImportDirs, allowedImportDirs);

  @override
  int get hashCode => Object.hash(
    enabled,
    port,
    followFocus,
    allowImageReturn,
    Object.hashAllUnordered(
      authorizedProjects.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    Object.hashAll(allowedImportDirs),
  );
}

/// 编辑器 AI 完整设置（不含任何 API Key）。
class AiSettings {
  const AiSettings({
    this.chat = const AiChatConfig(),
    this.image = const AiImageConfig(),
    this.mcp = const AiMcpConfig(),
    this.configVersion = 0,
  });

  final AiChatConfig chat;
  final AiImageConfig image;
  final AiMcpConfig mcp;
  final int configVersion;

  AiSettings copyWith({
    AiChatConfig? chat,
    AiImageConfig? image,
    AiMcpConfig? mcp,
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
      mcp: AiMcpConfig.fromJson(raw['mcp']),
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

  static const imageApiKeyKey = 'story_editor_ai_image_api_key_v1';
  static const String mcpTokenSecretKey = 'story_editor_mcp_token_v1';
  static const String _chatProviderKeyPrefix =
      'story_editor_ai_chat_provider_key_v2_';

  static String chatProviderApiKeyKey(String providerId) {
    final trimmed = providerId.trim();
    final sanitized = trimmed.isEmpty
        ? '_'
        : trimmed.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return '$_chatProviderKeyPrefix$sanitized';
  }

  final AssetStore store;
  final AiSecretStore _secretStore;

  /// 最近一次密钥操作是否因系统安全存储不可用而降级为仅内存暂存。
  bool usingFallbackMemoryOnly = false;
  String _memoryImageApiKey = '';
  String _memoryMcpToken = '';
  final Map<String, String> _memoryProviderKeys = <String, String>{};
  AiSettings _settings = const AiSettings();
  Future<void> _serialTail = Future<void>.value();

  AiSettings get current => _settings;

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _serialTail = _serialTail.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<AiSettings> load() => loadSettings();

  Future<AiSettings> loadSettings() => _runSerialized(() async {
    final settings = await _readPersistedSettings();
    var fallback = false;
    try {
      _memoryImageApiKey = await _secretStore.read(imageApiKeyKey) ?? '';
    } catch (_) {
      fallback = true;
    }
    usingFallbackMemoryOnly = fallback;
    _settings = settings;
    return settings;
  });

  String _normalizeProviderBaseUrl(
    AiChatProviderProfile provider, {
    bool? allowLanHttp,
  }) {
    final trimmed = provider.baseUrl.trim();
    if (trimmed.isEmpty) return '';
    final normalized = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      trimmed,
      protocol: provider.protocol,
      allowLanHttp: allowLanHttp ?? provider.allowLanHttp,
      compat: provider.compat,
    );
    return normalized.isValid ? normalized.baseUrl : trimmed;
  }

  String _comparisonProviderUrl(AiChatProviderProfile provider) {
    final trimmed = provider.baseUrl.trim();
    if (trimmed.isEmpty) return '';
    final normalized = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      trimmed,
      protocol: provider.protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    if (normalized.isValid) return normalized.baseUrl;
    var value = trimmed;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  AiChatProviderProfile _normalizedProvider(AiChatProviderProfile provider) {
    final trimmed = provider.baseUrl.trim();
    if (trimmed.isEmpty) {
      return provider.baseUrl == '' ? provider : provider.copyWith(baseUrl: '');
    }
    final normalizedUrl = _normalizeProviderBaseUrl(provider);
    return normalizedUrl == provider.baseUrl
        ? provider
        : provider.copyWith(baseUrl: normalizedUrl);
  }

  AiChatProviderProfile? _findProvider(AiChatConfig config, String providerId) {
    for (final provider in config.effectiveProviders) {
      if (provider.id == providerId) return provider;
    }
    return null;
  }

  Future<void> saveChatConfig(
    AiChatConfig next, {
    String? newApiKey,
    bool clearApiKey = false,
  }) => _runSerialized(() async {
    final currentSettings = await _readPersistedSettings();
    final targetId = next.activeProvider.id;
    final oldProvider = _findProvider(currentSettings.chat, targetId);
    final oldUrl = oldProvider == null
        ? ''
        : _comparisonProviderUrl(oldProvider);
    var nextChat = next;
    final active = next.activeProvider;
    final normalizedActive = _normalizedProvider(active);
    if (next.providers.isNotEmpty) {
      final list = next.providers
          .map(
            (provider) =>
                provider.id == active.id ? normalizedActive : provider,
          )
          .toList(growable: false);
      nextChat = AiChatConfig(
        enabled: next.enabled,
        activeProviderId: next.activeProviderId,
        providers: List<AiChatProviderProfile>.unmodifiable(list),
      );
    }
    final newUrl = _comparisonProviderUrl(nextChat.activeProvider);
    final urlChanged = oldProvider != null && oldUrl != newUrl;
    if (urlChanged) {
      nextChat = _replaceProviderOnConfig(
        nextChat,
        nextChat.activeProvider.copyWith(capabilityCache: null),
      );
    }
    if (clearApiKey) {
      await _deleteProviderKeyUnlocked(targetId);
    } else if (newApiKey != null) {
      await _writeProviderKeyUnlocked(targetId, newApiKey);
    } else if (urlChanged) {
      await _deleteProviderKeyUnlocked(targetId);
    }
    final updated = currentSettings.copyWith(
      chat: nextChat,
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  });

  AiChatConfig _replaceProviderOnConfig(
    AiChatConfig config,
    AiChatProviderProfile provider,
  ) {
    final list = config.providers
        .map((item) => item.id == provider.id ? provider : item)
        .toList(growable: false);
    return AiChatConfig(
      enabled: config.enabled,
      activeProviderId: config.activeProviderId,
      providers: List<AiChatProviderProfile>.unmodifiable(list),
    );
  }

  Future<void> saveChatProvider(
    AiChatProviderProfile provider, {
    String? newApiKey,
    bool clearApiKey = false,
    bool setActive = false,
  }) => _runSerialized(() async {
    final currentSettings = await _readPersistedSettings();
    final oldProvider = _findProvider(currentSettings.chat, provider.id);
    final normalized = _normalizedProvider(provider);
    final urlChanged =
        oldProvider != null &&
        _comparisonProviderUrl(oldProvider) !=
            _comparisonProviderUrl(normalized);
    final nextProvider = urlChanged
        ? normalized.copyWith(capabilityCache: null)
        : normalized;
    var nextChat = currentSettings.chat.withUpsertedProvider(nextProvider);
    if (setActive) {
      nextChat = nextChat.withActiveProvider(provider.id);
    }
    if (clearApiKey) {
      await _deleteProviderKeyUnlocked(provider.id);
    } else if (newApiKey != null) {
      await _writeProviderKeyUnlocked(provider.id, newApiKey);
    } else if (urlChanged) {
      await _deleteProviderKeyUnlocked(provider.id);
    }
    final updated = currentSettings.copyWith(
      chat: nextChat,
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  });

  Future<void> deleteChatProvider(String providerId) =>
      _runSerialized(() async {
        final currentSettings = await _readPersistedSettings();
        await _deleteProviderKeyUnlocked(providerId);
        final updated = currentSettings.copyWith(
          chat: currentSettings.chat.withoutProvider(providerId),
          configVersion: currentSettings.configVersion + 1,
        );
        await _writeSettings(updated);
      });

  Future<void> setActiveChatProvider(String providerId, {String? modelId}) =>
      _runSerialized(() async {
        final currentSettings = await _readPersistedSettings();
        final provider = _findProvider(currentSettings.chat, providerId);
        if (provider == null) return;
        var nextChat = currentSettings.chat;
        if (modelId != null) {
          nextChat = nextChat.withUpsertedProvider(
            provider.copyWith(activeModelId: modelId),
          );
        }
        nextChat = nextChat.withActiveProvider(providerId);
        final updated = currentSettings.copyWith(
          chat: nextChat,
          configVersion: currentSettings.configVersion + 1,
        );
        await _writeSettings(updated);
      });

  Future<String> readProviderApiKey(String providerId) =>
      _runSerialized(() => _readProviderKeyUnlocked(providerId));

  Future<void> writeProviderApiKey(String providerId, String value) =>
      _runSerialized(() => _writeProviderKeyUnlocked(providerId, value));

  Future<void> deleteProviderApiKey(String providerId) =>
      _runSerialized(() => _deleteProviderKeyUnlocked(providerId));

  Future<bool> hasProviderApiKey(String providerId) => _runSerialized(() async {
    final key = await _readProviderKeyUnlocked(providerId);
    return key.isNotEmpty;
  });

  Future<Map<String, bool>> readProviderKeyStatuses() =>
      _runSerialized(() async {
        final result = <String, bool>{};
        for (final provider in _settings.chat.effectiveProviders) {
          final key = await _readProviderKeyUnlocked(provider.id);
          result[provider.id] = key.isNotEmpty;
        }
        return result;
      });

  Future<String> _readProviderKeyUnlocked(String providerId) async {
    final normalizedId = providerId.trim();
    if (normalizedId.isEmpty) return '';
    final keyName = chatProviderApiKeyKey(normalizedId);
    String? stored;
    try {
      stored = await _secretStore.read(keyName);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
      return _memoryProviderKeys[normalizedId] ?? '';
    }
    if (stored != null && stored.isNotEmpty) {
      _memoryProviderKeys[normalizedId] = stored;
      return stored;
    }
    _memoryProviderKeys.remove(normalizedId);
    return '';
  }

  Future<void> _writeProviderKeyUnlocked(
    String providerId,
    String value,
  ) async {
    final normalizedId = providerId.trim();
    if (normalizedId.isEmpty) return;
    if (value.isEmpty) {
      await _deleteProviderKeyUnlocked(normalizedId);
      return;
    }
    _memoryProviderKeys[normalizedId] = value;
    final keyName = chatProviderApiKeyKey(normalizedId);
    try {
      await _secretStore.write(keyName, value);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
  }

  Future<void> _deleteProviderKeyUnlocked(String providerId) async {
    final normalizedId = providerId.trim();
    if (normalizedId.isEmpty) return;
    _memoryProviderKeys.remove(normalizedId);
    try {
      await _secretStore.delete(chatProviderApiKeyKey(normalizedId));
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
  }

  Future<void> clearChatConfig() => _runSerialized(() async {
    final currentSettings = await _readPersistedSettings();
    for (final provider in currentSettings.chat.effectiveProviders) {
      await _deleteProviderKeyUnlocked(provider.id);
    }
    final updated = currentSettings.copyWith(
      chat: const AiChatConfig(),
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  });

  Future<void> saveImageConfig(
    AiImageConfig next, {
    String? newApiKey,
    bool clearApiKey = false,
  }) => _runSerialized(() async {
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
        : _comparisonBaseUrl(nextImage.baseUrl, next.allowLanHttp, image: true);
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
  });

  Future<void> clearImageConfig() => _runSerialized(() async {
    final currentSettings = await _readPersistedSettings();
    await _deleteSecret(imageApiKeyKey, isChat: false);
    final updated = currentSettings.copyWith(
      image: const AiImageConfig(),
      configVersion: currentSettings.configVersion + 1,
    );
    await _writeSettings(updated);
  });

  /// 导出当前持久化 AI 配置与全部非空 API Key，供备份快照使用。
  Future<
    ({
      AiSettings settings,
      Map<String, String> providerApiKeys,
      String imageApiKey,
    })
  >
  exportSnapshot() => _runSerialized(() async {
    final settings = await _readPersistedSettings();
    final keys = <String, String>{};
    var anyFallback = false;
    // 遍历全部有效供应商，避免非当前激活供应商的密钥被漏导。
    for (final provider in settings.chat.effectiveProviders) {
      final key = await _readProviderKeyUnlocked(provider.id);
      if (usingFallbackMemoryOnly) anyFallback = true;
      if (key.isNotEmpty) keys[provider.id] = key;
    }
    String imageKey;
    try {
      imageKey = await _secretStore.read(imageApiKeyKey) ?? '';
      _memoryImageApiKey = imageKey;
    } catch (_) {
      anyFallback = true;
      imageKey = _memoryImageApiKey;
    }
    usingFallbackMemoryOnly = anyFallback;
    return (
      settings: settings,
      providerApiKeys: Map<String, String>.unmodifiable(keys),
      imageApiKey: imageKey,
    );
  });

  /// 从备份快照恢复 AI 配置与密钥；`overwrite` 为 false 时按供应商 id 智能合并。
  Future<void> importSnapshot({
    required AiSettings settings,
    required Map<String, String> providerApiKeys,
    required String imageApiKey,
    required bool overwrite,
  }) => _runSerialized(() async {
    final local = await _readPersistedSettings();
    final remoteProviders = settings.chat.effectiveProviders;
    final remoteIds = remoteProviders.map((provider) => provider.id).toSet();
    if (overwrite) {
      for (final provider in local.chat.effectiveProviders) {
        if (!remoteIds.contains(provider.id)) {
          await _deleteProviderKeyUnlocked(provider.id);
        }
      }
      for (final provider in remoteProviders) {
        final key = providerApiKeys[provider.id] ?? '';
        if (key.isNotEmpty) {
          await _writeProviderKeyUnlocked(provider.id, key);
        } else {
          await _deleteProviderKeyUnlocked(provider.id);
        }
      }
      if (imageApiKey.isNotEmpty) {
        await _writeSecret(imageApiKeyKey, imageApiKey, isChat: false);
      } else {
        await _deleteSecret(imageApiKeyKey, isChat: false);
      }
      final nextVersion =
          (local.configVersion > settings.configVersion
              ? local.configVersion
              : settings.configVersion) +
          1;
      // 本机 MCP 开关、端口、导入目录与作品授权属于设备本地状态，不被远端备份覆盖。
      await _writeSettings(
        settings.copyWith(mcp: local.mcp, configVersion: nextVersion),
      );
      return;
    }

    final localProviders = <String, AiChatProviderProfile>{
      for (final provider in local.chat.effectiveProviders)
        provider.id: provider,
    };
    final remoteById = <String, AiChatProviderProfile>{
      for (final provider in remoteProviders) provider.id: provider,
    };
    final mergedProviders = <AiChatProviderProfile>[];
    for (final provider in local.chat.effectiveProviders) {
      mergedProviders.add(remoteById[provider.id] ?? provider);
    }
    for (final provider in remoteProviders) {
      if (!localProviders.containsKey(provider.id)) {
        mergedProviders.add(provider);
      }
    }
    final mergedIds = mergedProviders.map((provider) => provider.id).toSet();

    for (final id in <String>{...localProviders.keys, ...remoteById.keys}) {
      final remoteKey = providerApiKeys[id] ?? '';
      final localProvider = localProviders[id];
      final remoteProvider = remoteById[id];
      if (remoteKey.isNotEmpty) {
        await _writeProviderKeyUnlocked(id, remoteKey);
      } else if (localProvider == null) {
        await _deleteProviderKeyUnlocked(id);
      } else if (remoteProvider != null &&
          _comparisonProviderUrl(localProvider) !=
              _comparisonProviderUrl(remoteProvider)) {
        // 密钥绑定服务地址：合并后地址变化时不得沿用本地旧密钥。
        await _deleteProviderKeyUnlocked(id);
      }
      // 远端无同 ID 供应商或 URL 未变更且远端密钥为空时保留本地已有密钥。
    }

    final remoteActive = settings.chat.activeProviderId.trim();
    var activeId = local.chat.activeProviderId.trim();
    if (remoteActive.isNotEmpty && mergedIds.contains(remoteActive)) {
      activeId = remoteActive;
    } else if (!mergedIds.contains(activeId)) {
      activeId = mergedProviders.isEmpty ? '' : mergedProviders.first.id;
    }
    final mergedEnabled =
        local.chat.enabled ||
        (remoteProviders.isNotEmpty && settings.chat.enabled);

    AiImageConfig nextImage;
    final remoteImageUrl = settings.image.baseUrl.trim();
    if (remoteImageUrl.isNotEmpty) {
      nextImage = settings.image;
      if (imageApiKey.isNotEmpty) {
        await _writeSecret(imageApiKeyKey, imageApiKey, isChat: false);
      } else {
        final localUrl = _comparisonBaseUrl(
          local.image.baseUrl,
          local.image.allowLanHttp,
          image: true,
        );
        final nextUrl = _comparisonBaseUrl(
          settings.image.baseUrl,
          settings.image.allowLanHttp,
          image: true,
        );
        if (localUrl != nextUrl) {
          await _deleteSecret(imageApiKeyKey, isChat: false);
        }
        // URL 未变更时保留本地生图密钥。
      }
    } else if (local.image.baseUrl.trim().isNotEmpty) {
      nextImage = local.image;
    } else {
      nextImage = settings.image;
      if (imageApiKey.isNotEmpty) {
        await _writeSecret(imageApiKeyKey, imageApiKey, isChat: false);
      }
    }

    final nextVersion =
        (local.configVersion > settings.configVersion
            ? local.configVersion
            : settings.configVersion) +
        1;
    final updated = local.copyWith(
      chat: AiChatConfig(
        enabled: mergedEnabled,
        activeProviderId: activeId,
        providers: List<AiChatProviderProfile>.unmodifiable(mergedProviders),
      ),
      image: nextImage,
      configVersion: nextVersion,
    );
    await _writeSettings(updated);
  });

  Future<String> readChatApiKey() => _runSerialized(() async {
    final providerId = _settings.chat.activeProvider.id;
    return _readProviderKeyUnlocked(providerId);
  });

  Future<String> readImageApiKey() => _runSerialized(() async {
    try {
      final value = await _secretStore.read(imageApiKeyKey) ?? '';
      _memoryImageApiKey = value;
      usingFallbackMemoryOnly = false;
      return value;
    } catch (_) {
      usingFallbackMemoryOnly = true;
      return _memoryImageApiKey;
    }
  });

  /// 保存 MCP 配置并递增配置版本；令牌不随设置落盘。
  Future<AiSettings> saveMcpConfig(AiMcpConfig mcp) => _runSerialized(() async {
    final current = await _readPersistedSettings();
    final updated = current.copyWith(
      mcp: mcp.copyWith(),
      configVersion: current.configVersion + 1,
    );
    await _writeSettings(updated);
    return updated;
  });

  /// 读取已保存的 MCP Bearer Token；未生成或已清除时返回 null。
  Future<String?> readMcpToken() => _runSerialized(_readMcpTokenUnlocked);

  /// 返回现有令牌，不存在时生成 32 字节随机令牌并写入安全存储。
  Future<String> ensureMcpToken() => _runSerialized(() async {
    final existing = await _readMcpTokenUnlocked();
    if (existing != null) return existing;
    return _writeMcpTokenUnlocked(_generateMcpToken());
  });

  /// 强制生成新令牌并覆盖安全存储中的旧值。
  Future<String> rotateMcpToken() =>
      _runSerialized(() => _writeMcpTokenUnlocked(_generateMcpToken()));

  Future<void> clearMcpToken() => _runSerialized(() async {
    _memoryMcpToken = '';
    try {
      await _secretStore.delete(mcpTokenSecretKey);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
  });

  Future<String?> _readMcpTokenUnlocked() async {
    try {
      final value = await _secretStore.read(mcpTokenSecretKey);
      _memoryMcpToken = value ?? '';
      usingFallbackMemoryOnly = false;
      return (value == null || value.isEmpty) ? null : value;
    } catch (_) {
      usingFallbackMemoryOnly = true;
      return _memoryMcpToken.isEmpty ? null : _memoryMcpToken;
    }
  }

  String _generateMcpToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  Future<String> _writeMcpTokenUnlocked(String token) async {
    _memoryMcpToken = token;
    try {
      await _secretStore.write(mcpTokenSecretKey, token);
      usingFallbackMemoryOnly = false;
    } catch (_) {
      usingFallbackMemoryOnly = true;
    }
    return token;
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
    final bytes = Uint8List.fromList(
      utf8.encode(jsonEncode(settings.toJson())),
    );
    await store.writeLocalRecord(aiSettingsRecordUri, bytes);
    _settings = settings;
  }

  Future<void> _writeSecret(
    String key,
    String value, {
    required bool isChat,
  }) async {
    if (!isChat) {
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
    if (!isChat) {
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

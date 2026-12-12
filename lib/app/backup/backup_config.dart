import 'dart:convert';

import 'package:flutter/foundation.dart'
    show TargetPlatform, Uint8List, defaultTargetPlatform, kIsWeb;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'package:arknights_story_player/story_player/data/asset_store.dart';

/// 远程备份协议类型。
enum BackupProviderType { webdav, s3 }

/// 需要纳入备份与恢复的数据范围。
class BackupScope {
  const BackupScope({
    this.includeReadingProgress = true,
    this.includeCreations = true,
    this.includeSettings = false,
  });

  final bool includeReadingProgress;
  final bool includeCreations;
  final bool includeSettings;

  bool get hasAny =>
      includeReadingProgress || includeCreations || includeSettings;

  BackupScope copyWith({
    bool? includeReadingProgress,
    bool? includeCreations,
    bool? includeSettings,
  }) => BackupScope(
    includeReadingProgress:
        includeReadingProgress ?? this.includeReadingProgress,
    includeCreations: includeCreations ?? this.includeCreations,
    includeSettings: includeSettings ?? this.includeSettings,
  );

  Map<String, Object> toJson() => {
    'includeReadingProgress': includeReadingProgress,
    'includeCreations': includeCreations,
    'includeSettings': includeSettings,
  };

  factory BackupScope.fromJson(Object? raw) {
    if (raw is! Map) return const BackupScope();
    return BackupScope(
      includeReadingProgress: raw['includeReadingProgress'] is bool
          ? raw['includeReadingProgress'] as bool
          : true,
      includeCreations: raw['includeCreations'] is bool
          ? raw['includeCreations'] as bool
          : true,
      includeSettings: raw['includeSettings'] is bool
          ? raw['includeSettings'] as bool
          : false,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BackupScope &&
      other.includeReadingProgress == includeReadingProgress &&
      other.includeCreations == includeCreations &&
      other.includeSettings == includeSettings;

  @override
  int get hashCode =>
      Object.hash(includeReadingProgress, includeCreations, includeSettings);
}

/// WebDAV 连接配置。
class WebDavConfig {
  const WebDavConfig({
    this.baseUrl = '',
    this.username = '',
    this.password = '',
    this.remotePath = '/ArkArchive',
  });

  final String baseUrl;
  final String username;
  final String password;
  final String remotePath;

  WebDavConfig copyWith({
    String? baseUrl,
    String? username,
    String? password,
    String? remotePath,
  }) => WebDavConfig(
    baseUrl: baseUrl ?? this.baseUrl,
    username: username ?? this.username,
    password: password ?? this.password,
    remotePath: remotePath ?? this.remotePath,
  );

  /// 校验配置完整性，返回首条错误说明；通过时返回 null。
  String? validate() {
    final trimmedUrl = baseUrl.trim();
    if (trimmedUrl.isEmpty) return '请填写 WebDAV 服务器地址';
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'WebDAV 服务器地址需为有效的 http 或 https 地址';
    }
    if (username.trim().isEmpty) return '请填写 WebDAV 用户名';
    if (password.isEmpty) return '请填写 WebDAV 密码或应用专用密码';
    return null;
  }

  /// 仅导出非敏感字段用于普通 JSON 持久化。
  Map<String, Object> toPublicJson() => {
    'baseUrl': baseUrl.trim(),
    'username': username.trim(),
    'remotePath': remotePath.trim().isEmpty ? '/ArkArchive' : remotePath.trim(),
  };

  factory WebDavConfig.fromPublicJson(Object? raw, {String password = ''}) {
    if (raw is! Map) return WebDavConfig(password: password);
    return WebDavConfig(
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      username: raw['username'] is String ? raw['username'] as String : '',
      password: password,
      remotePath:
          raw['remotePath'] is String &&
              (raw['remotePath'] as String).trim().isNotEmpty
          ? raw['remotePath'] as String
          : '/ArkArchive',
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WebDavConfig &&
      other.baseUrl == baseUrl &&
      other.username == username &&
      other.password == password &&
      other.remotePath == remotePath;

  @override
  int get hashCode => Object.hash(baseUrl, username, password, remotePath);
}

/// S3 兼容对象存储连接配置。
class S3Config {
  const S3Config({
    this.endpoint = '',
    this.region = 'auto',
    this.bucket = '',
    this.accessKeyId = '',
    this.secretAccessKey = '',
    this.prefix = 'arkarchive/',
    this.pathStyle = true,
  });

  final String endpoint;
  final String region;
  final String bucket;
  final String accessKeyId;
  final String secretAccessKey;
  final String prefix;
  final bool pathStyle;

  S3Config copyWith({
    String? endpoint,
    String? region,
    String? bucket,
    String? accessKeyId,
    String? secretAccessKey,
    String? prefix,
    bool? pathStyle,
  }) => S3Config(
    endpoint: endpoint ?? this.endpoint,
    region: region ?? this.region,
    bucket: bucket ?? this.bucket,
    accessKeyId: accessKeyId ?? this.accessKeyId,
    secretAccessKey: secretAccessKey ?? this.secretAccessKey,
    prefix: prefix ?? this.prefix,
    pathStyle: pathStyle ?? this.pathStyle,
  );

  /// 校验配置完整性，返回首条错误说明；通过时返回 null。
  String? validate() {
    final trimmedEndpoint = endpoint.trim();
    if (trimmedEndpoint.isEmpty) return '请填写 S3 Endpoint 地址';
    final uri = Uri.tryParse(trimmedEndpoint);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'S3 Endpoint 需为有效的 http 或 https 地址';
    }
    if (region.trim().isEmpty) return '请填写 Region（如 auto 或 us-east-1）';
    if (bucket.trim().isEmpty) return '请填写 Bucket 名称';
    if (accessKeyId.trim().isEmpty) return '请填写 Access Key ID';
    if (secretAccessKey.isEmpty) return '请填写 Secret Access Key';
    return null;
  }

  /// 仅导出非敏感字段用于普通 JSON 持久化。
  Map<String, Object> toPublicJson() => {
    'endpoint': endpoint.trim(),
    'region': region.trim().isEmpty ? 'auto' : region.trim(),
    'bucket': bucket.trim(),
    'accessKeyId': accessKeyId.trim(),
    'prefix': prefix.trim(),
    'pathStyle': pathStyle,
  };

  factory S3Config.fromPublicJson(Object? raw, {String secretAccessKey = ''}) {
    if (raw is! Map) return S3Config(secretAccessKey: secretAccessKey);
    return S3Config(
      endpoint: raw['endpoint'] is String ? raw['endpoint'] as String : '',
      region:
          raw['region'] is String && (raw['region'] as String).trim().isNotEmpty
          ? raw['region'] as String
          : 'auto',
      bucket: raw['bucket'] is String ? raw['bucket'] as String : '',
      accessKeyId:
          raw['accessKeyId'] is String ? raw['accessKeyId'] as String : '',
      secretAccessKey: secretAccessKey,
      prefix: raw['prefix'] is String ? raw['prefix'] as String : 'arkarchive/',
      pathStyle: raw['pathStyle'] is bool ? raw['pathStyle'] as bool : true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is S3Config &&
      other.endpoint == endpoint &&
      other.region == region &&
      other.bucket == bucket &&
      other.accessKeyId == accessKeyId &&
      other.secretAccessKey == secretAccessKey &&
      other.prefix == prefix &&
      other.pathStyle == pathStyle;

  @override
  int get hashCode => Object.hash(
    endpoint,
    region,
    bucket,
    accessKeyId,
    secretAccessKey,
    prefix,
    pathStyle,
  );
}

/// 远程备份完整配置。
class BackupConfig {
  const BackupConfig({
    this.activeProvider = BackupProviderType.webdav,
    this.webdav = const WebDavConfig(),
    this.s3 = const S3Config(),
    this.scope = const BackupScope(),
  });

  final BackupProviderType activeProvider;
  final WebDavConfig webdav;
  final S3Config s3;
  final BackupScope scope;

  String? validateActiveProvider() => switch (activeProvider) {
    BackupProviderType.webdav => webdav.validate(),
    BackupProviderType.s3 => s3.validate(),
  };

  BackupConfig copyWith({
    BackupProviderType? activeProvider,
    WebDavConfig? webdav,
    S3Config? s3,
    BackupScope? scope,
  }) => BackupConfig(
    activeProvider: activeProvider ?? this.activeProvider,
    webdav: webdav ?? this.webdav,
    s3: s3 ?? this.s3,
    scope: scope ?? this.scope,
  );

  Map<String, Object> toPublicJson() => {
    'version': 1,
    'activeProvider': activeProvider.name,
    'webdav': webdav.toPublicJson(),
    's3': s3.toPublicJson(),
    'scope': scope.toJson(),
  };

  factory BackupConfig.fromPublicJson(
    Object? raw, {
    String webdavPassword = '',
    String s3SecretAccessKey = '',
  }) {
    if (raw is! Map) {
      return BackupConfig(
        webdav: WebDavConfig(password: webdavPassword),
        s3: S3Config(secretAccessKey: s3SecretAccessKey),
      );
    }
    final providerName = raw['activeProvider'];
    final provider = providerName == BackupProviderType.s3.name
        ? BackupProviderType.s3
        : BackupProviderType.webdav;
    return BackupConfig(
      activeProvider: provider,
      webdav: WebDavConfig.fromPublicJson(
        raw['webdav'],
        password: webdavPassword,
      ),
      s3: S3Config.fromPublicJson(
        raw['s3'],
        secretAccessKey: s3SecretAccessKey,
      ),
      scope: BackupScope.fromJson(raw['scope']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BackupConfig &&
      other.activeProvider == activeProvider &&
      other.webdav == webdav &&
      other.s3 == s3 &&
      other.scope == scope;

  @override
  int get hashCode => Object.hash(activeProvider, webdav, s3, scope);
}

/// 最近一次备份或恢复的结果记录。
class BackupLastRecord {
  const BackupLastRecord({
    required this.action,
    required this.provider,
    required this.at,
    required this.success,
    required this.summary,
  });

  /// `backup` 或 `restore`。
  final String action;
  final BackupProviderType provider;
  final DateTime at;
  final bool success;
  final String summary;

  Map<String, Object> toJson() => {
    'action': action,
    'provider': provider.name,
    'at': at.toUtc().toIso8601String(),
    'success': success,
    'summary': summary,
  };

  static BackupLastRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final action = raw['action'];
    final atRaw = raw['at'];
    final success = raw['success'];
    final summary = raw['summary'];
    if (action is! String ||
        atRaw is! String ||
        success is! bool ||
        summary is! String) {
      return null;
    }
    final at = DateTime.tryParse(atRaw)?.toUtc();
    if (at == null) return null;
    final provider = raw['provider'] == BackupProviderType.s3.name
        ? BackupProviderType.s3
        : BackupProviderType.webdav;
    return BackupLastRecord(
      action: action,
      provider: provider,
      at: at,
      success: success,
      summary: summary,
    );
  }
}

/// 密钥安全存储抽象接口，便于单元测试注入与跨平台降级。
abstract class BackupSecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 基于 `flutter_secure_storage` 的系统安全存储实现。
///
/// macOS 关闭 `usesDataProtectionKeychain` 以兼容无签名 Ad-hoc 构建，
/// 避免强制要求 `keychain-access-groups` entitlement。
class PlatformBackupSecretStore implements BackupSecretStore {
  PlatformBackupSecretStore({FlutterSecureStorage? storage})
    : _storage = storage ?? _defaultStorage();

  final FlutterSecureStorage _storage;

  static FlutterSecureStorage _defaultStorage() {
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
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

/// 备份配置与密钥持久化管理：非敏感字段存 `AssetStore`，密钥优先存系统安全存储，
/// 不可用时自动降级到应用私有存储并标记状态。
class BackupConfigRepository {
  BackupConfigRepository({
    required this.store,
    BackupSecretStore? secretStore,
  }) : _secretStore = secretStore ?? PlatformBackupSecretStore();

  static const _webdavPasswordKey = 'arkarchive.backup.webdav.password';
  static const _s3SecretKey = 'arkarchive.backup.s3.secret_access_key';

  final AssetStore store;
  final BackupSecretStore _secretStore;

  /// 最近一次读写密钥时是否降级到了应用私有存储。
  bool usingFallbackSecretStorage = false;

  Future<BackupConfig> loadConfig() async {
    Object? publicJson;
    try {
      final raw = await store.readLocalRecord(AssetStore.backupConfigUri);
      if (raw != null && raw.isNotEmpty) {
        publicJson = jsonDecode(utf8.decode(raw));
      }
    } catch (_) {
      // 损坏的配置文件回退默认空配置。
    }
    final secrets = await _readSecrets();
    return BackupConfig.fromPublicJson(
      publicJson,
      webdavPassword: secrets.$1,
      s3SecretAccessKey: secrets.$2,
    );
  }

  Future<void> saveConfig(BackupConfig config) async {
    final bytes = Uint8List.fromList(
      utf8.encode(jsonEncode(config.toPublicJson())),
    );
    await store.writeLocalRecord(AssetStore.backupConfigUri, bytes);
    await _writeSecrets(config.webdav.password, config.s3.secretAccessKey);
  }

  Future<BackupLastRecord?> loadLastRecord() async {
    try {
      final raw = await store.readLocalRecord(AssetStore.backupStateUri);
      if (raw == null || raw.isEmpty) return null;
      return BackupLastRecord.fromJson(jsonDecode(utf8.decode(raw)));
    } catch (_) {
      return null;
    }
  }

  Future<void> saveLastRecord(BackupLastRecord record) async {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(record.toJson())));
    await store.writeLocalRecord(AssetStore.backupStateUri, bytes);
  }

  Future<(String, String)> _readSecrets() async {
    try {
      final webdavPassword = await _secretStore.read(_webdavPasswordKey);
      final s3Secret = await _secretStore.read(_s3SecretKey);
      if (webdavPassword != null || s3Secret != null) {
        usingFallbackSecretStorage = false;
        return (webdavPassword ?? '', s3Secret ?? '');
      }
      // 安全存储无值时检查是否存在降级记录（例如先前在受限环境写入）。
      final fallback = await _readFallbackSecrets();
      if (fallback.$1.isNotEmpty || fallback.$2.isNotEmpty) {
        usingFallbackSecretStorage = true;
        return fallback;
      }
      usingFallbackSecretStorage = false;
      return ('', '');
    } catch (_) {
      usingFallbackSecretStorage = true;
      return _readFallbackSecrets();
    }
  }

  Future<void> _writeSecrets(String webdavPassword, String s3Secret) async {
    try {
      if (webdavPassword.isEmpty) {
        await _secretStore.delete(_webdavPasswordKey);
      } else {
        await _secretStore.write(_webdavPasswordKey, webdavPassword);
      }
      if (s3Secret.isEmpty) {
        await _secretStore.delete(_s3SecretKey);
      } else {
        await _secretStore.write(_s3SecretKey, s3Secret);
      }
      usingFallbackSecretStorage = false;
      await store.deleteLocalRecord(AssetStore.backupSecretFallbackUri);
    } catch (_) {
      usingFallbackSecretStorage = true;
      final payload = jsonEncode({
        'webdavPassword': webdavPassword,
        's3SecretAccessKey': s3Secret,
      });
      await store.writeLocalRecord(
        AssetStore.backupSecretFallbackUri,
        Uint8List.fromList(utf8.encode(payload)),
      );
    }
  }

  Future<(String, String)> _readFallbackSecrets() async {
    try {
      final raw = await store.readLocalRecord(
        AssetStore.backupSecretFallbackUri,
      );
      if (raw == null || raw.isEmpty) return ('', '');
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map) return ('', '');
      return (
        decoded['webdavPassword'] is String
            ? decoded['webdavPassword'] as String
            : '',
        decoded['s3SecretAccessKey'] is String
            ? decoded['s3SecretAccessKey'] as String
            : '',
      );
    } catch (_) {
      return ('', '');
    }
  }
}

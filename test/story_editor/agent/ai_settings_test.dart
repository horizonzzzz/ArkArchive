import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../../helpers/memory_cache.dart';

AssetStore _newAssetStore() {
  final store = AssetStore(cache: MemoryCache());
  addTearDown(store.close);
  return store;
}

void main() {
  group('AiEndpointValidator URL 规范化', () {
    test('对话地址保留路径前缀、去末尾斜杠并剥离 chat/completions 后缀', () {
      final result = AiEndpointValidator.normalizeChatBaseUrl(
        'https://gateway.example.com/proxy/openai/v1/chat/completions/',
      );
      expect(result.isValid, isTrue);
      expect(result.baseUrl, 'https://gateway.example.com/proxy/openai/v1');
      expect(result.normalizedBaseUrl, result.baseUrl);
      expect(
        result.actualRequestUrl,
        'https://gateway.example.com/proxy/openai/v1/chat/completions',
      );
      expect(
        result.modelsUrl,
        'https://gateway.example.com/proxy/openai/v1/models',
      );
      expect(result.plaintextWarning, isNull);
    });

    test('默认端口归一化去除，非默认端口保留', () {
      final defaultPort = AiEndpointValidator.normalizeChatBaseUrl(
        'https://api.example.com:443/v1/',
      );
      expect(defaultPort.baseUrl, 'https://api.example.com/v1');

      final customPort = AiEndpointValidator.normalizeChatBaseUrl(
        'https://api.example.com:8443/openai/',
      );
      expect(customPort.baseUrl, 'https://api.example.com:8443/openai');
      expect(
        customPort.actualRequestUrl,
        'https://api.example.com:8443/openai/chat/completions',
      );
    });

    test('生图地址剥离 generations 与 edits 后缀', () {
      final generations = AiEndpointValidator.normalizeImageBaseUrl(
        'https://img.example.com/v1/images/generations/',
      );
      expect(generations.isValid, isTrue);
      expect(generations.baseUrl, 'https://img.example.com/v1');
      expect(
        generations.generationsUrl,
        'https://img.example.com/v1/images/generations',
      );
      expect(generations.editsUrl, 'https://img.example.com/v1/images/edits');
      expect(generations.modelsUrl, 'https://img.example.com/v1/models');

      final edits = AiEndpointValidator.normalizeImageBaseUrl(
        'https://img.example.com/v1/images/edits',
      );
      expect(edits.baseUrl, 'https://img.example.com/v1');
      expect(edits.modelsUrl, 'https://img.example.com/v1/models');
    });

    test('拒绝空地址、非 HTTP 协议、内嵌凭据与查询参数', () {
      expect(AiEndpointValidator.normalizeChatBaseUrl(' ').isValid, isFalse);
      expect(
        AiEndpointValidator.normalizeChatBaseUrl('ftp://example.com/v1')
            .isValid,
        isFalse,
      );
      expect(
        AiEndpointValidator.normalizeChatBaseUrl(
          'https://user:pass@example.com/v1',
        ).isValid,
        isFalse,
      );
      expect(
        AiEndpointValidator.normalizeChatBaseUrl('https://example.com/v1?key=1')
            .isValid,
        isFalse,
      );
    });
  });

  group('AiEndpointValidator 协议与地址安全', () {
    test('默认拒绝明文 HTTP，公网 HTTP 即使开启局域网开关也拒绝', () {
      final defaultLocal = AiEndpointValidator.normalizeChatBaseUrl(
        'http://localhost:11434/v1',
      );
      expect(defaultLocal.isValid, isFalse);

      final publicLan = AiEndpointValidator.normalizeChatBaseUrl(
        'http://api.example.com/v1',
        allowLanHttp: true,
      );
      expect(publicLan.isValid, isFalse);

      final publicIp = AiEndpointValidator.normalizeChatBaseUrl(
        'http://8.8.8.8/v1',
        allowLanHttp: true,
      );
      expect(publicIp.isValid, isFalse);
    });

    test('允许本地与 RFC1918 私网明文 HTTP，并返回明文提示', () {
      final allowed = [
        'http://localhost:11434/v1',
        'http://127.0.0.1:8080/v1',
        'http://[::1]:8080/v1',
        'http://10.0.0.5/v1',
        'http://172.16.0.1/v1',
        'http://172.31.255.254/v1',
        'http://192.168.1.20/v1',
      ];
      for (final raw in allowed) {
        final result = AiEndpointValidator.normalizeChatBaseUrl(
          raw,
          allowLanHttp: true,
        );
        expect(result.isValid, isTrue, reason: raw);
        expect(result.hasPlaintextWarning, isTrue, reason: raw);
        expect(result.plaintextWarning, isNotEmpty, reason: raw);
      }

      final outsidePrivateRange = AiEndpointValidator.normalizeChatBaseUrl(
        'http://172.32.0.1/v1',
        allowLanHttp: true,
      );
      expect(outsidePrivateRange.isValid, isFalse);
    });

    test('同时允许私网 HTTPS 且不产生明文提示', () {
      final result = AiEndpointValidator.normalizeImageBaseUrl(
        'https://192.168.1.20:9443/v1',
      );
      expect(result.isValid, isTrue);
      expect(result.plaintextWarning, isNull);
    });

    test('严禁云元数据与链路本地地址', () {
      final blocked = [
        'http://169.254.169.254/latest',
        'https://169.254.169.254/latest/meta-data',
        'https://169.254.10.1/v1',
        'http://[fe80::1]/v1',
        'https://[fe80::1]/v1',
        'https://[fc00::1]/v1',
        'https://[fd00::1]/v1',
        'https://[::ffff:169.254.169.254]/v1',
        'https://metadata.google.internal/computeMetadata/v1',
      ];
      for (final raw in blocked) {
        final result = AiEndpointValidator.normalizeChatBaseUrl(
          raw,
          allowLanHttp: true,
        );
        expect(result.isValid, isFalse, reason: raw);
      }

      expect(
        AiEndpointValidator.isMetadataOrLinkLocalHost('169.254.169.254'),
        isTrue,
      );
      expect(AiEndpointValidator.isMetadataOrLinkLocalHost('fe80::1'), isTrue);
      expect(AiEndpointValidator.isMetadataOrLinkLocalHost('fc00::1'), isTrue);
      expect(
        AiEndpointValidator.isMetadataOrLinkLocalHost('api.example.com'),
        isFalse,
      );
    });

    test('辅助地址判定与 origin 计算', () {
      expect(AiEndpointValidator.isPrivateOrLoopbackHost('localhost'), isTrue);
      expect(AiEndpointValidator.isPrivateOrLoopbackHost('127.0.0.1'), isTrue);
      expect(AiEndpointValidator.isPrivateOrLoopbackHost('::1'), isTrue);
      expect(AiEndpointValidator.isPrivateOrLoopbackHost('172.20.1.1'), isTrue);
      expect(
        AiEndpointValidator.isPrivateOrLoopbackHost('192.168.0.10'),
        isTrue,
      );
      expect(
        AiEndpointValidator.isPrivateOrLoopbackHost('169.254.169.254'),
        isFalse,
      );
      expect(AiEndpointValidator.isPrivateOrLoopbackHost('8.8.8.8'), isFalse);

      expect(
        AiEndpointValidator.originOf(
          Uri.parse('HTTPS://Example.COM:443/path?q=1'),
        ),
        'https://example.com:443',
      );
      expect(
        AiEndpointValidator.originOf(Uri.parse('https://example.com/path')),
        'https://example.com:443',
      );
      expect(
        AiEndpointValidator.originOf(Uri.parse('http://127.0.0.1:8080/x')),
        'http://127.0.0.1:8080',
      );
    });
  });

  group('validateImageDownloadUrl 同源与跨源下载判定', () {
    final endpoint = Uri.parse('https://img.example.com/v1');

    test('同源 HTTPS 放行且允许携带 Bearer Key', () {
      final decision = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://img.example.com:443/files/out.png'),
        configuredImageBaseUrl: endpoint,
      );
      expect(decision.allowed, isTrue);
      expect(decision.sameOriginAsEndpoint, isTrue);
      expect(decision.sendBearerKey, isTrue);
    });

    test('同源局域网 HTTP 按端点开关放行，关闭时拒绝', () {
      final localEndpoint = Uri.parse('http://192.168.1.10:8080/v1');
      final blocked = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('http://192.168.1.10:8080/files/a.png'),
        configuredImageBaseUrl: localEndpoint,
      );
      expect(blocked.allowed, isFalse);

      final allowed = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('http://192.168.1.10:8080/files/a.png'),
        configuredImageBaseUrl: localEndpoint,
        allowLanHttp: true,
      );
      expect(allowed.allowed, isTrue);
      expect(allowed.sameOriginAsEndpoint, isTrue);
      expect(allowed.sendBearerKey, isTrue);
    });

    test('跨源公网 HTTPS 放行但禁止携带 Bearer Key', () {
      final decision = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://cdn.example.net/images/a.png'),
        configuredImageBaseUrl: endpoint,
      );
      expect(decision.allowed, isTrue);
      expect(decision.sameOriginAsEndpoint, isFalse);
      expect(decision.sendBearerKey, isFalse);
    });

    test('跨源拒绝 HTTP、回环、私网与元数据地址', () {
      final blocked = [
        'http://cdn.example.net/images/a.png',
        'https://localhost/a.png',
        'https://127.0.0.1/a.png',
        'https://192.168.1.5/a.png',
        'https://10.0.0.2/a.png',
        'https://169.254.169.254/a.png',
        'https://[fe80::1]/a.png',
        'https://[fc00::1]/a.png',
      ];
      for (final raw in blocked) {
        final decision = AiEndpointValidator.validateImageDownloadUrl(
          Uri.parse(raw),
          configuredImageBaseUrl: endpoint,
          allowLanHttp: true,
        );
        expect(decision.allowed, isFalse, reason: raw);
      }
    });

    test('未配置端点时仅放行公网 HTTPS 且视为跨源', () {
      final publicDecision = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://cdn.example.net/a.png'),
      );
      expect(publicDecision.allowed, isTrue);
      expect(publicDecision.sameOriginAsEndpoint, isFalse);

      final privateDecision = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://192.168.1.5/a.png'),
      );
      expect(privateDecision.allowed, isFalse);
    });
  });

  group('配置模型序列化与默认值', () {
    test('ModelCapabilityCache 往返序列化与匹配', () {
      final cache = ModelCapabilityCache(
        baseUrl: 'https://api.example.com/v1/',
        modelId: 'gpt-4.1',
        authOk: true,
        toolsOk: true,
        visionOk: false,
        testedAt: DateTime.utc(2026, 12, 22, 8, 30),
        errorSummary: 'vision unsupported',
      );
      final restored = ModelCapabilityCache.fromJson(cache.toJson());
      expect(restored, cache);
      expect(restored.matches('https://api.example.com/v1', 'gpt-4.1'), isTrue);
      expect(
        restored.matches('https://api.example.com/v2', 'gpt-4.1'),
        isFalse,
      );
      expect(restored.matches('https://api.example.com/v1', 'gpt-4o'), isFalse);
    });

    test('AiChatConfig 默认值、copyWith 清空能力缓存与 JSON 往返', () {
      const defaults = AiChatConfig();
      expect(defaults.enabled, isFalse);
      expect(defaults.allowLanHttp, isFalse);
      expect(defaults.capabilityCache, isNull);

      final withCache = defaults.copyWith(
        enabled: true,
        activeProviderId: 'default',
        providers: const [
          AiChatProviderProfile(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://api.example.com/v1',
            activeModelId: 'gpt-4.1',
            capabilityCache: ModelCapabilityCache(
              baseUrl: 'https://api.example.com/v1',
              modelId: 'gpt-4.1',
              authOk: true,
            ),
          ),
        ],
      );
      expect(withCache.capabilityCache, isNotNull);
      final cleared = withCache.copyWith(
        providers: [withCache.activeProvider.copyWith(capabilityCache: null)],
      );
      expect(cleared.capabilityCache, isNull);

      final restored = AiChatConfig.fromJson(withCache.toJson());
      expect(restored, withCache);
    });

    test('AiImageConfig 默认值与 response_format 自动策略', () {
      const defaults = AiImageConfig();
      expect(defaults.enabled, isFalse);
      expect(defaults.status, ImageServiceStatus.unconfigured);
      expect(defaults.supportsEdits, isTrue);
      expect(defaults.maxReferenceImages, 4);
      expect(defaults.maxReferenceFileBytes, 10 * 1024 * 1024);
      expect(defaults.sendResponseFormat, isNull);
      expect(defaults.supportsTransparentBackground, isFalse);

      expect(
        const AiImageConfig(modelId: 'gpt-image-1').effectiveSendResponseFormat,
        isFalse,
      );
      expect(
        const AiImageConfig(modelId: 'GPT-Image-2').effectiveSendResponseFormat,
        isFalse,
      );
      expect(
        const AiImageConfig(modelId: 'dall-e-3').effectiveSendResponseFormat,
        isTrue,
      );
      expect(
        const AiImageConfig(
          modelId: 'gpt-image-1',
          sendResponseFormat: true,
        ).effectiveSendResponseFormat,
        isTrue,
      );
      expect(
        const AiImageConfig(
          modelId: 'dall-e-3',
          sendResponseFormat: false,
        ).effectiveSendResponseFormat,
        isFalse,
      );

      final explicit = const AiImageConfig(
        enabled: true,
        baseUrl: 'https://img.example.com/v1',
        modelId: 'gpt-image-1',
        allowLanHttp: true,
        status: ImageServiceStatus.verified,
        supportsEdits: false,
        maxReferenceImages: 2,
        maxReferenceFileBytes: 2048,
        sendResponseFormat: true,
        supportsTransparentBackground: true,
      );
      final restored = AiImageConfig.fromJson(explicit.toJson());
      expect(restored, explicit);

      final autoAgain = explicit.copyWith(sendResponseFormat: null);
      expect(autoAgain.sendResponseFormat, isNull);
      expect(autoAgain.effectiveSendResponseFormat, isFalse);
    });

    test('AiModelProfile 与 AiSettings 往返序列化', () {

      const profileDefaults = AiModelProfile(modelId: 'gpt-4.1');
      expect(profileDefaults.supportsVision, isTrue);
      expect(profileDefaults.supportsThinking, isFalse);
      expect(profileDefaults.reasoningEfforts, isEmpty);
      expect(profileDefaults.reasoningEffort, '');
      expect(profileDefaults.shouldSendThinkingParam, isFalse);

      final thinkingProfile = const AiModelProfile(
        modelId: 'o3-mini',
        displayName: 'O3 Mini',
        supportsVision: false,
        supportsThinking: true,
        reasoningEfforts: ['low', 'high'],
        reasoningEffort: 'high',
      );
      expect(thinkingProfile.shouldSendThinkingParam, isTrue);
      expect(
        AiModelProfile.fromJson(thinkingProfile.toJson()),
        thinkingProfile,
      );
      expect(
        const AiModelProfile(
          modelId: 'm',
          supportsThinking: true,
        ).shouldSendThinkingParam,
        isFalse,
      );
      final settings = AiSettings(
        chat: AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'o3-mini',
              modelProfiles: {
                'gpt-4.1': profileDefaults,
                'o3-mini': thinkingProfile,
              },
            ),
          ],
        ),
        image: const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'gpt-image-1',
          status: ImageServiceStatus.configured,
        ),
        configVersion: 7,
      );
      final restored = AiSettings.fromJson(settings.toJson());
      expect(restored, settings);

      // 忽略旧版 privacy 字段，未识别与缺失字段安全回退默认值。
      final legacy = AiSettings.fromJson({
        'configVersion': 2,
        'privacy': {'allowImageEgress': false, 'firstSendNoticeAccepted': true},
        'chat': {'enabled': true, 'baseUrl': 'https://api.example.com/v1'},
        'mcp': {'enabled': true},
      });
      expect(legacy.configVersion, 2);
      expect(legacy.chat.modelProfiles, isEmpty);
      expect(legacy.chat.effectiveSupportsVision, isTrue);

      final fallback = AiSettings.fromJson({'configVersion': 'bad'});
      expect(fallback, const AiSettings());
    });

    test('AiModelProfile 规范化思考强度与 JSON 解析', () {
      expect(
        AiModelProfile.normalizeReasoningEfforts([' high ', '', 'low', 'high']),
        ['high', 'low'],
      );

      final parsed = AiModelProfile.fromJson({
        'modelId': 'm1',
        'supportsThinking': true,
        'reasoningEffort': 'high',
      });
      expect(parsed.reasoningEffort, 'high');
      expect(parsed.reasoningEfforts, ['high']);

      final empty = AiModelProfile.fromJson({
        'modelId': 'm2',
        'supportsThinking': true,
      });
      expect(empty.reasoningEffort, '');
      expect(empty.reasoningEfforts, isEmpty);
    });

    test('effectiveSupportsVision 优先级：模型配置 > 匹配探测缓存 > 默认允许', () {
      const base = 'https://api.example.com/v1';
      const noCache = AiChatConfig(
        activeProviderId: 'default',
        providers: [
          AiChatProviderProfile(
            id: 'default',
            name: 'Default',
            baseUrl: base,
            activeModelId: 'm1',
          ),
        ],
      );
      expect(noCache.effectiveSupportsVision, isTrue);

      const cacheFalse = AiChatConfig(
        activeProviderId: 'default',
        providers: [
          AiChatProviderProfile(
            id: 'default',
            name: 'Default',
            baseUrl: base,
            activeModelId: 'm1',
            capabilityCache: ModelCapabilityCache(
              baseUrl: base,
              modelId: 'm1',
              authOk: true,
              toolsOk: true,
              visionOk: false,
            ),
          ),
        ],
      );
      expect(cacheFalse.effectiveSupportsVision, isFalse);

      // 模型不匹配时不沿用旧缓存，默认允许。
      final otherModel = cacheFalse.copyWith(
        providers: [cacheFalse.activeProvider.copyWith(activeModelId: 'm2')],
      );
      expect(otherModel.effectiveSupportsVision, isTrue);

      // 显式模型配置覆盖探测结果。
      final overriddenTrue = cacheFalse.copyWith(
        providers: [
          cacheFalse.activeProvider.copyWith(
            modelProfiles: const {
              'm1': AiModelProfile(modelId: 'm1', supportsVision: true),
            },
          ),
        ],
      );
      expect(overriddenTrue.effectiveSupportsVision, isTrue);

      final overriddenFalse = noCache.copyWith(
        providers: [
          noCache.activeProvider.copyWith(
            modelProfiles: const {
              'm1': AiModelProfile(modelId: 'm1', supportsVision: false),
            },
          ),
        ],
      );
      expect(overriddenFalse.effectiveSupportsVision, isFalse);
    });

    test('上下文上限默认值、解析、格式化与往返序列化', () {
      const profile = AiModelProfile(modelId: 'ctx-model');
      expect(AiModelProfile.defaultContextWindowTokens, 256000);
      expect(AiModelProfile.defaultCompressThresholdRatio, 0.85);
      expect(profile.contextWindowTokens, isNull);
      expect(profile.effectiveContextWindowTokens, 256000);
      expect(profile.compressTriggerTokens, 217600);

      expect(AiModelProfile.parseContextWindowTokens(128000), 128000);
      expect(AiModelProfile.parseContextWindowTokens(128000.0), 128000);
      expect(AiModelProfile.parseContextWindowTokens('128k'), 128000);
      expect(AiModelProfile.parseContextWindowTokens(' 256K '), 256000);
      expect(AiModelProfile.parseContextWindowTokens('1m'), 1000000);
      expect(AiModelProfile.parseContextWindowTokens('2M'), 2000000);
      expect(AiModelProfile.parseContextWindowTokens(0), isNull);
      expect(AiModelProfile.parseContextWindowTokens(-1), isNull);
      expect(AiModelProfile.parseContextWindowTokens(''), isNull);
      expect(AiModelProfile.parseContextWindowTokens('abc'), isNull);
      expect(AiModelProfile.parseContextWindowTokens(double.nan), isNull);
      expect(AiModelProfile.parseContextWindowTokens(double.infinity), isNull);
      expect(AiModelProfile.parseContextWindowTokens(null), isNull);

      expect(AiModelProfile.formatContextWindowTokens(256000), '256K');
      expect(AiModelProfile.formatContextWindowTokens(128000), '128K');
      expect(AiModelProfile.formatContextWindowTokens(1000000), '1M');
      expect(AiModelProfile.formatContextWindowTokens(150000), '150K');
      expect(AiModelProfile.formatContextWindowTokens(217600), '217600');

      final configured = profile.copyWith(contextWindowTokens: 128000);
      expect(configured.effectiveContextWindowTokens, 128000);
      expect(configured.compressTriggerTokens, 108800);
      expect(configured.copyWith(displayName: 'x').contextWindowTokens, 128000);
      expect(configured.toJson()['contextWindowTokens'], 128000);
      expect(AiModelProfile.fromJson(configured.toJson()), configured);

      final cleared = configured.copyWith(clearContextWindowTokens: true);
      expect(cleared.contextWindowTokens, isNull);
      expect(cleared.effectiveContextWindowTokens, 256000);
      expect(cleared.compressTriggerTokens, 217600);
      expect(cleared.toJson().containsKey('contextWindowTokens'), isFalse);

      final legacy = AiModelProfile.fromJson({'modelId': 'legacy'});
      expect(legacy.contextWindowTokens, isNull);
      expect(legacy.effectiveContextWindowTokens, 256000);
    });

    test('AiChatConfig 上下文上限跟随 activeModelProfile', () {
      const noProfile = AiChatConfig(
        activeProviderId: 'default',
        providers: [
          AiChatProviderProfile(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://api.example.com/v1',
            activeModelId: 'm1',
          ),
        ],
      );
      expect(noProfile.effectiveContextWindowTokens, 256000);
      expect(noProfile.compressTriggerTokens, 217600);

      final configured = noProfile.copyWith(
        providers: [
          noProfile.activeProvider.copyWith(
            modelProfiles: const {
              'm1': AiModelProfile(modelId: 'm1', contextWindowTokens: 128000),
            },
          ),
        ],
      );
      expect(configured.effectiveContextWindowTokens, 128000);
      expect(configured.compressTriggerTokens, 108800);

      final defaultProfile = configured.copyWith(
        providers: [
          configured.activeProvider.copyWith(
            modelProfiles: const {'m1': AiModelProfile(modelId: 'm1')},
          ),
        ],
      );
      expect(defaultProfile.effectiveContextWindowTokens, 256000);
      expect(defaultProfile.compressTriggerTokens, 217600);
    });
  });

  group('AiSettingsRepository 密钥隔离与安全存储', () {
    test('对话与生图密钥使用独立键且明文不落盘', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );

      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://shared.example.com/v1/chat/completions',
              activeModelId: 'gpt-4.1',
            ),
          ],
        ),
        newApiKey: 'chat-secret-key',
      );
      await repo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://shared.example.com/v1/images/generations',
          modelId: 'gpt-image-1',
          status: ImageServiceStatus.configured,
        ),
        newApiKey: 'image-secret-key',
      );

      expect(await repo.readChatApiKey(), 'chat-secret-key');
      expect(await repo.readImageApiKey(), 'image-secret-key');
      expect(
        secretStore.values[AiSettingsRepository.chatProviderApiKeyKey(
          'default',
        )],
        'chat-secret-key',
      );
      expect(
        secretStore.values[AiSettingsRepository.imageApiKeyKey],
        'image-secret-key',
      );
      expect(
        AiSettingsRepository.chatProviderApiKeyKey('default'),
        isNot(AiSettingsRepository.imageApiKeyKey),
      );

      final raw = await assetStore.readLocalRecord(aiSettingsRecordUri);
      expect(raw, isNotNull);
      final persisted = utf8.decode(raw!);
      expect(persisted, isNot(contains('chat-secret-key')));
      expect(persisted, isNot(contains('image-secret-key')));

      final loaded = await repo.loadSettings();
      expect(loaded.chat.baseUrl, 'https://shared.example.com/v1');
      expect(loaded.image.baseUrl, 'https://shared.example.com/v1');
      expect(loaded.chat.modelId, 'gpt-4.1');
      expect(loaded.image.modelId, 'gpt-image-1');
    });

    test('URL 规范化后未变化时保留密钥与能力缓存，变化且未传新 Key 时自动解绑', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );

      const cache = ModelCapabilityCache(
        baseUrl: 'https://api.example.com/v1',
        modelId: 'gpt-4.1',
        authOk: true,
        toolsOk: true,
      );
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1/chat/completions',
              activeModelId: 'gpt-4.1',
              capabilityCache: cache,
            ),
          ],
        ),
        newApiKey: 'old-chat-key',
      );

      // 等价规范化地址（尾斜杠差异）不应清除密钥与缓存。
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1/',
              activeModelId: 'gpt-4.1',
              capabilityCache: cache,
            ),
          ],
        ),
      );
      expect(await repo.readChatApiKey(), 'old-chat-key');
      expect((await repo.loadSettings()).chat.capabilityCache, cache);
      final versionAfterSameUrl = (await repo.loadSettings()).configVersion;

      // 更换基础地址且未传新 Key：自动解绑并清空能力缓存，版本递增。
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://other.example.com/v1',
              activeModelId: 'gpt-4.1',
              capabilityCache: cache,
            ),
          ],
        ),
      );
      expect(await repo.readChatApiKey(), '');
      expect(
        secretStore.values.containsKey(
          AiSettingsRepository.chatProviderApiKeyKey('default'),
        ),
        isFalse,
      );
      final changed = await repo.loadSettings();
      expect(changed.chat.capabilityCache, isNull);
      expect(changed.configVersion, greaterThan(versionAfterSameUrl));

      // 更换地址同时传入新 Key：重新绑定并仍清空旧缓存。
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://third.example.com/v1',
              activeModelId: 'gpt-4.1',
              capabilityCache: cache,
            ),
          ],
        ),
        newApiKey: 'new-chat-key',
      );
      expect(await repo.readChatApiKey(), 'new-chat-key');
      expect((await repo.loadSettings()).chat.capabilityCache, isNull);
    });

    test('生图换地址自动解绑且不影响对话密钥，反之亦然', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );

      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'gpt-4.1',
            ),
          ],
        ),
        newApiKey: 'chat-key',
      );
      await repo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'gpt-image-1',
        ),
        newApiKey: 'image-key',
      );
      final before = await repo.loadSettings();

      await repo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img2.example.com/v1',
          modelId: 'gpt-image-1',
        ),
      );
      expect(await repo.readImageApiKey(), '');
      expect(await repo.readChatApiKey(), 'chat-key');
      final afterImage = await repo.loadSettings();
      expect(afterImage.configVersion, before.configVersion + 1);

      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api2.example.com/v1',
              activeModelId: 'gpt-4.1',
            ),
          ],
        ),
      );
      expect(await repo.readChatApiKey(), '');
      expect(await repo.readImageApiKey(), '');
    });

    test('clear 方法清理对应配置与密钥并保留其他配置', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );

      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'gpt-4.1',
            ),
          ],
        ),
        newApiKey: 'chat-key',
      );
      await repo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'gpt-image-1',
        ),
        newApiKey: 'image-key',
      );

      var settings = await repo.loadSettings();
      await repo.clearChatConfig();
      settings = await repo.loadSettings();
      expect(settings.chat, const AiChatConfig());
      expect(await repo.readChatApiKey(), '');
      expect(settings.image.enabled, isTrue);
      expect(await repo.readImageApiKey(), 'image-key');

      await repo.clearImageConfig();
      settings = await repo.loadSettings();
      expect(settings.image, const AiImageConfig());
      expect(await repo.readImageApiKey(), '');
    });

    test('安全存储失败时降级为仅内存，不将明文 Key 写入持久化记录', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore(failOperations: true);
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );

      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'default',
          providers: [
            AiChatProviderProfile(
              id: 'default',
              name: 'Default',
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'gpt-4.1',
            ),
          ],
        ),
        newApiKey: 'memory-only-key',
      );
      expect(repo.usingFallbackMemoryOnly, isTrue);
      expect(await repo.readChatApiKey(), 'memory-only-key');
      expect(secretStore.values, isEmpty);

      final raw = await assetStore.readLocalRecord(aiSettingsRecordUri);
      expect(raw, isNotNull);
      expect(utf8.decode(raw!), isNot(contains('memory-only-key')));

      final anotherRepo = AiSettingsRepository(
        store: assetStore,
        secretStore: secretStore,
      );
      expect(await anotherRepo.readImageApiKey(), '');
      expect(await anotherRepo.readChatApiKey(), '');
      expect(anotherRepo.usingFallbackMemoryOnly, isTrue);
    });

    test('损坏的持久化记录回退默认配置', () async {
      final assetStore = _newAssetStore();
      await assetStore.writeLocalRecord(
        aiSettingsRecordUri,
        Uint8List.fromList(utf8.encode('{not-json')),
      );
      final repo = AiSettingsRepository(
        store: assetStore,
        secretStore: MemoryAiSecretStore(),
      );
      final settings = await repo.loadSettings();
      expect(settings, const AiSettings());
    });

    test('合并恢复时同名对话供应商地址变更且远端密钥为空会删除本地旧密钥', () async {
      final repo = AiSettingsRepository(
        store: _newAssetStore(),
        secretStore: MemoryAiSecretStore(),
      );
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [
            AiChatProviderProfile(
              id: 'p1',
              name: '旧网关',
              baseUrl: 'https://old.example.com/v1',
              activeModelId: 'm1',
            ),
          ],
        ),
        newApiKey: 'local-key',
      );

      await repo.importSnapshot(
        settings: const AiSettings(
          chat: AiChatConfig(
            enabled: true,
            activeProviderId: 'p1',
            providers: [
              AiChatProviderProfile(
                id: 'p1',
                name: '新网关',
                baseUrl: 'https://new.example.com/v1',
                activeModelId: 'm1',
              ),
            ],
          ),
        ),
        providerApiKeys: const {},
        imageApiKey: '',
        overwrite: false,
      );

      expect(await repo.readProviderApiKey('p1'), '');
      final merged = await repo.loadSettings();
      expect(merged.chat.providerById('p1')?.baseUrl, 'https://new.example.com/v1');
    });

    test('合并恢复时同名对话供应商地址规范化后未变则保留本地密钥', () async {
      final repo = AiSettingsRepository(
        store: _newAssetStore(),
        secretStore: MemoryAiSecretStore(),
      );
      await repo.saveChatConfig(
        const AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [
            AiChatProviderProfile(
              id: 'p1',
              name: '网关',
              baseUrl: 'https://api.example.com/v1',
              activeModelId: 'm1',
            ),
          ],
        ),
        newApiKey: 'local-key',
      );

      await repo.importSnapshot(
        settings: const AiSettings(
          chat: AiChatConfig(
            enabled: true,
            activeProviderId: 'p1',
            providers: [
              AiChatProviderProfile(
                id: 'p1',
                name: '网关',
                baseUrl: 'https://api.example.com:443/v1/',
                activeModelId: 'm1',
              ),
            ],
          ),
        ),
        providerApiKeys: const {},
        imageApiKey: '',
        overwrite: false,
      );

      expect(await repo.readProviderApiKey('p1'), 'local-key');
    });
  });
}

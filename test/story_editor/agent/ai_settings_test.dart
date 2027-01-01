import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/models_dev_catalog.dart';
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';

import '../../helpers/memory_cache.dart';
import 'agent_ui_test_helpers.dart';

AssetStore _newAssetStore() {
  final store = AssetStore(cache: MemoryCache());
  addTearDown(store.close);
  return store;
}

AiSettingsRepository _newRepository(
  AssetStore store, {
  MemoryAiSecretStore? secretStore,
}) => AiSettingsRepository(
  store: store,
  secretStore: secretStore ?? MemoryAiSecretStore(),
);

void main() {
  group('AiEndpointValidator URL 规范化与地址安全', () {
    test('对话与生图地址规范化：前缀保留、端口归一、后缀剥离与非法输入', () {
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

      for (final raw in <String>[
        ' ',
        'ftp://example.com/v1',
        'https://user:pass@example.com/v1',
        'https://example.com/v1?key=1',
      ]) {
        expect(
          AiEndpointValidator.normalizeChatBaseUrl(raw).isValid,
          isFalse,
          reason: raw,
        );
      }
    });

    test('4 协议 URL 规范化：OpenAI 剥离后缀、Anthropic 防 /v1/v1、Gemini 版本段', () {
      final completions = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://gateway.example.com/proxy/v1/chat/completions/',
        protocol: ChatApiProtocol.openaiCompletions,
      );
      expect(completions.isValid, isTrue);
      expect(completions.baseUrl, 'https://gateway.example.com/proxy/v1');
      expect(
        completions.actualRequestUrl,
        'https://gateway.example.com/proxy/v1/chat/completions',
      );
      expect(
        completions.modelsUrl,
        'https://gateway.example.com/proxy/v1/models',
      );

      final responses = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://api.openai.com/v1/responses',
        protocol: ChatApiProtocol.openaiResponses,
      );
      expect(responses.baseUrl, 'https://api.openai.com/v1');
      expect(responses.actualRequestUrl, 'https://api.openai.com/v1/responses');
      expect(responses.modelsUrl, 'https://api.openai.com/v1/models');

      for (final raw in <String>[
        'https://api.anthropic.com/v1/messages',
        'https://api.anthropic.com/v1/messages/',
        'https://api.anthropic.com/v1',
        'https://api.anthropic.com/v1/',
        'https://api.anthropic.com',
      ]) {
        final result = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
          raw,
          protocol: ChatApiProtocol.anthropicMessages,
        );
        expect(result.isValid, isTrue, reason: raw);
        expect(result.baseUrl, 'https://api.anthropic.com', reason: raw);
        expect(
          result.actualRequestUrl,
          'https://api.anthropic.com/v1/messages',
          reason: raw,
        );
        expect(
          result.modelsUrl,
          'https://api.anthropic.com/v1/models',
          reason: raw,
        );
        expect(result.actualRequestUrl, isNot(contains('/v1/v1')), reason: raw);
      }

      final withQuery = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent?alt=sse',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(withQuery.isValid, isFalse);
      final v1beta = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:streamGenerateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(v1beta.isValid, isTrue);
      expect(
        v1beta.baseUrl,
        'https://generativelanguage.googleapis.com/v1beta',
      );
      expect(
        v1beta.actualRequestUrl,
        'https://generativelanguage.googleapis.com/v1beta/models/{model}:streamGenerateContent',
      );
      expect(
        v1beta.modelsUrl,
        'https://generativelanguage.googleapis.com/v1beta/models',
      );
      final proxyPrefix = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://relay.example.com/models-proxy/v1beta/models/gemini-2.5-pro:generateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(proxyPrefix.isValid, isTrue);
      expect(
        proxyPrefix.baseUrl,
        'https://relay.example.com/models-proxy/v1beta',
      );
      final v1 = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com/v1:generateContent',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(v1.baseUrl, 'https://generativelanguage.googleapis.com/v1');
      final bare = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com',
        protocol: ChatApiProtocol.googleGenerativeAi,
      );
      expect(bare.baseUrl, 'https://generativelanguage.googleapis.com/v1beta');
      final compatV1 = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
        'https://generativelanguage.googleapis.com',
        protocol: ChatApiProtocol.googleGenerativeAi,
        compat: const ChatApiCompat(googleApiVersion: 'v1'),
      );
      expect(compatV1.baseUrl, 'https://generativelanguage.googleapis.com/v1');
    });

    test('协议与地址安全：明文开关、内网、私网 HTTPS 与元数据禁令', () {
      expect(
        AiEndpointValidator.normalizeChatBaseUrl('http://localhost:11434/v1')
            .isValid,
        isFalse,
      );
      for (final raw in <String>[
        'http://api.example.com/v1',
        'http://8.8.8.8/v1',
      ]) {
        expect(
          AiEndpointValidator.normalizeChatBaseUrl(
            raw,
            allowLanHttp: true,
          ).isValid,
          isFalse,
          reason: raw,
        );
      }
      for (final raw in <String>[
        'http://localhost:11434/v1',
        'http://127.0.0.1:8080/v1',
        'http://[::1]:8080/v1',
        'http://10.0.0.5/v1',
        'http://172.16.0.1/v1',
        'http://172.31.255.254/v1',
        'http://192.168.1.20/v1',
      ]) {
        final result = AiEndpointValidator.normalizeChatBaseUrl(
          raw,
          allowLanHttp: true,
        );
        expect(result.isValid, isTrue, reason: raw);
        expect(result.hasPlaintextWarning, isTrue, reason: raw);
        expect(result.plaintextWarning, isNotEmpty, reason: raw);
      }
      expect(
        AiEndpointValidator.normalizeChatBaseUrl(
          'http://172.32.0.1/v1',
          allowLanHttp: true,
        ).isValid,
        isFalse,
      );
      final privateHttps = AiEndpointValidator.normalizeImageBaseUrl(
        'https://192.168.1.20:9443/v1',
      );
      expect(privateHttps.isValid, isTrue);
      expect(privateHttps.plaintextWarning, isNull);

      for (final raw in <String>[
        'http://169.254.169.254/latest',
        'https://169.254.169.254/latest/meta-data',
        'https://169.254.10.1/v1',
        'http://[fe80::1]/v1',
        'https://[fe80::1]/v1',
        'https://[fc00::1]/v1',
        'https://[fd00::1]/v1',
        'https://[::ffff:169.254.169.254]/v1',
        'https://metadata.google.internal/computeMetadata/v1',
      ]) {
        expect(
          AiEndpointValidator.normalizeChatBaseUrl(
            raw,
            allowLanHttp: true,
          ).isValid,
          isFalse,
          reason: raw,
        );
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
      for (final host in <String>[
        'localhost',
        '127.0.0.1',
        '::1',
        '172.20.1.1',
        '192.168.0.10',
      ]) {
        expect(
          AiEndpointValidator.isPrivateOrLoopbackHost(host),
          isTrue,
          reason: host,
        );
      }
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

    test('validateImageDownloadUrl 表驱动：同源 Bearer、跨源禁带与私网拒绝', () {
      final endpoint = Uri.parse('https://img.example.com/v1');
      final sameOrigin = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://img.example.com:443/files/out.png'),
        configuredImageBaseUrl: endpoint,
      );
      expect(sameOrigin.allowed, isTrue);
      expect(sameOrigin.sameOriginAsEndpoint, isTrue);
      expect(sameOrigin.sendBearerKey, isTrue);

      final localEndpoint = Uri.parse('http://192.168.1.10:8080/v1');
      final blockedLocal = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('http://192.168.1.10:8080/files/a.png'),
        configuredImageBaseUrl: localEndpoint,
      );
      expect(blockedLocal.allowed, isFalse);
      final allowedLocal = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('http://192.168.1.10:8080/files/a.png'),
        configuredImageBaseUrl: localEndpoint,
        allowLanHttp: true,
      );
      expect(allowedLocal.allowed, isTrue);
      expect(allowedLocal.sameOriginAsEndpoint, isTrue);
      expect(allowedLocal.sendBearerKey, isTrue);

      final crossOrigin = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://cdn.example.net/images/a.png'),
        configuredImageBaseUrl: endpoint,
      );
      expect(crossOrigin.allowed, isTrue);
      expect(crossOrigin.sameOriginAsEndpoint, isFalse);
      expect(crossOrigin.sendBearerKey, isFalse);

      for (final raw in <String>[
        'http://cdn.example.net/images/a.png',
        'https://localhost/a.png',
        'https://127.0.0.1/a.png',
        'https://192.168.1.5/a.png',
        'https://10.0.0.2/a.png',
        'https://169.254.169.254/a.png',
        'https://[fe80::1]/a.png',
        'https://[fc00::1]/a.png',
      ]) {
        final decision = AiEndpointValidator.validateImageDownloadUrl(
          Uri.parse(raw),
          configuredImageBaseUrl: endpoint,
          allowLanHttp: true,
        );
        expect(decision.allowed, isFalse, reason: raw);
      }

      final noEndpointPublic = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://cdn.example.net/a.png'),
      );
      expect(noEndpointPublic.allowed, isTrue);
      expect(noEndpointPublic.sameOriginAsEndpoint, isFalse);
      final noEndpointPrivate = AiEndpointValidator.validateImageDownloadUrl(
        Uri.parse('https://192.168.1.5/a.png'),
      );
      expect(noEndpointPrivate.allowed, isFalse);
    });
  });

  group('配置模型序列化与默认值', () {
    test('ModelCapabilityCache 与 AiChatConfig 往返、copyWith 清空能力缓存', () {
      final cache = ModelCapabilityCache(
        baseUrl: 'https://api.example.com/v1/',
        modelId: 'gpt-4.1',
        authOk: true,
        toolsOk: true,
        visionOk: false,
        testedAt: DateTime.utc(2026, 12, 22, 8, 30),
        errorSummary: 'vision unsupported',
      );
      final restoredCache = ModelCapabilityCache.fromJson(cache.toJson());
      expect(restoredCache, cache);
      expect(
        restoredCache.matches('https://api.example.com/v1', 'gpt-4.1'),
        isTrue,
      );
      expect(
        restoredCache.matches('https://api.example.com/v2', 'gpt-4.1'),
        isFalse,
      );
      expect(
        restoredCache.matches('https://api.example.com/v1', 'gpt-4o'),
        isFalse,
      );

      const defaults = AiChatConfig();
      expect(defaults.enabled, isFalse);
      expect(defaults.allowLanHttp, isFalse);
      expect(defaults.capabilityCache, isNull);

      final provider = testProvider(
        id: 'default',
        name: 'Default',
        modelId: 'gpt-4.1',
        capabilityCache: const ModelCapabilityCache(
          baseUrl: 'https://api.example.com/v1',
          modelId: 'gpt-4.1',
          authOk: true,
        ),
      );
      final withCache = defaults.copyWith(
        enabled: true,
        activeProviderId: 'default',
        providers: <AiChatProviderProfile>[provider],
      );
      expect(withCache.capabilityCache, isNotNull);
      final cleared = withCache.copyWith(
        providers: <AiChatProviderProfile>[
          withCache.activeProvider.copyWith(capabilityCache: null),
        ],
      );
      expect(cleared.capabilityCache, isNull);
      expect(AiChatConfig.fromJson(withCache.toJson()), withCache);
    });

    test('AiImageConfig 默认值、response_format 自动策略与往返', () {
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

      const explicit = AiImageConfig(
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
      expect(AiImageConfig.fromJson(explicit.toJson()), explicit);
      final autoAgain = explicit.copyWith(sendResponseFormat: null);
      expect(autoAgain.sendResponseFormat, isNull);
      expect(autoAgain.effectiveSendResponseFormat, isFalse);
    });

    test('AiModelProfile 与 AiSettings 序列化、思考规范与上下文上限', () {
      const profileDefaults = AiModelProfile(modelId: 'gpt-4.1');
      expect(profileDefaults.supportsVision, isTrue);
      expect(profileDefaults.supportsThinking, isFalse);
      expect(profileDefaults.reasoningEfforts, isEmpty);
      expect(profileDefaults.reasoningEffort, '');
      expect(profileDefaults.shouldSendThinkingParam, isFalse);

      const thinkingProfile = AiModelProfile(
        modelId: 'o3-mini',
        displayName: 'O3 Mini',
        supportsVision: false,
        supportsThinking: true,
        reasoningEfforts: <String>['low', 'high'],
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
      expect(
        AiModelProfile.normalizeReasoningEfforts(<String>[
          ' high ',
          '',
          'low',
          'high',
        ]),
        <String>['high', 'low'],
      );
      final parsed = AiModelProfile.fromJson(<String, Object?>{
        'modelId': 'm1',
        'supportsThinking': true,
        'reasoningEffort': 'high',
      });
      expect(parsed.reasoningEffort, 'high');
      expect(parsed.reasoningEfforts, <String>['high']);
      final emptyProfile = AiModelProfile.fromJson(<String, Object?>{
        'modelId': 'm2',
        'supportsThinking': true,
      });
      expect(emptyProfile.reasoningEffort, '');
      expect(emptyProfile.reasoningEfforts, isEmpty);

      final settings = AiSettings(
        chat: testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            modelId: 'o3-mini',
            models: <String, AiModelProfile>{
              'gpt-4.1': profileDefaults,
              'o3-mini': thinkingProfile,
            },
          ),
        ),
        image: const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'gpt-image-1',
          status: ImageServiceStatus.configured,
        ),
        configVersion: 7,
      );
      expect(AiSettings.fromJson(settings.toJson()), settings);
      final legacy = AiSettings.fromJson(<String, Object?>{
        'configVersion': 2,
        'privacy': <String, Object?>{
          'allowImageEgress': false,
          'firstSendNoticeAccepted': true,
        },
        'chat': <String, Object?>{
          'enabled': true,
          'baseUrl': 'https://api.example.com/v1',
        },
        'mcp': <String, Object?>{'enabled': true},
      });
      expect(legacy.configVersion, 2);
      expect(legacy.chat.modelProfiles, isEmpty);
      expect(legacy.chat.effectiveSupportsVision, isTrue);
      expect(
        AiSettings.fromJson(<String, Object?>{'configVersion': 'bad'}),
        const AiSettings(),
      );

      expect(AiModelProfile.defaultContextWindowTokens, 256000);
      expect(AiModelProfile.defaultCompressThresholdRatio, 0.85);
      expect(profileDefaults.contextWindowTokens, isNull);
      expect(profileDefaults.effectiveContextWindowTokens, 256000);
      expect(profileDefaults.compressTriggerTokens, 217600);
      expect(AiModelProfile.parseContextWindowTokens(128000), 128000);
      expect(AiModelProfile.parseContextWindowTokens(128000.0), 128000);
      expect(AiModelProfile.parseContextWindowTokens('128k'), 128000);
      expect(AiModelProfile.parseContextWindowTokens(' 256K '), 256000);
      expect(AiModelProfile.parseContextWindowTokens('1m'), 1000000);
      expect(AiModelProfile.parseContextWindowTokens('2M'), 2000000);
      for (final invalid in <Object?>[
        0,
        -1,
        '',
        'abc',
        double.nan,
        double.infinity,
        null,
      ]) {
        expect(
          AiModelProfile.parseContextWindowTokens(invalid),
          isNull,
          reason: '$invalid',
        );
      }
      expect(AiModelProfile.formatContextWindowTokens(256000), '256K');
      expect(AiModelProfile.formatContextWindowTokens(128000), '128K');
      expect(AiModelProfile.formatContextWindowTokens(1000000), '1M');
      expect(AiModelProfile.formatContextWindowTokens(150000), '150K');
      expect(AiModelProfile.formatContextWindowTokens(217600), '217600');
      final configured = profileDefaults.copyWith(contextWindowTokens: 128000);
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
      final oldProfile = AiModelProfile.fromJson(<String, Object?>{
        'modelId': 'legacy',
      });
      expect(oldProfile.contextWindowTokens, isNull);
      expect(oldProfile.effectiveContextWindowTokens, 256000);
    });

    test('effectiveSupportsVision 优先级与上下文上限跟随 activeModelProfile', () {
      const base = 'https://api.example.com/v1';
      final noCache = testChatConfig(
        testProvider(
          modelId: 'm1',
          baseUrl: base,
          models: const <String, AiModelProfile>{},
        ),
      );
      expect(noCache.effectiveSupportsVision, isTrue);

      final cacheFalse = testChatConfig(
        testProvider(
          modelId: 'm1',
          baseUrl: base,
          models: const <String, AiModelProfile>{},
          capabilityCache: const ModelCapabilityCache(
            baseUrl: base,
            modelId: 'm1',
            authOk: true,
            toolsOk: true,
            visionOk: false,
          ),
        ),
      );
      expect(cacheFalse.effectiveSupportsVision, isFalse);
      final otherModel = cacheFalse.copyWith(
        providers: <AiChatProviderProfile>[
          cacheFalse.activeProvider.copyWith(activeModelId: 'm2'),
        ],
      );
      expect(otherModel.effectiveSupportsVision, isTrue);
      final overriddenTrue = cacheFalse.copyWith(
        providers: <AiChatProviderProfile>[
          cacheFalse.activeProvider.copyWith(
            modelProfiles: const <String, AiModelProfile>{
              'm1': AiModelProfile(modelId: 'm1', supportsVision: true),
            },
          ),
        ],
      );
      expect(overriddenTrue.effectiveSupportsVision, isTrue);
      final overriddenFalse = noCache.copyWith(
        providers: <AiChatProviderProfile>[
          noCache.activeProvider.copyWith(
            modelProfiles: const <String, AiModelProfile>{
              'm1': AiModelProfile(modelId: 'm1', supportsVision: false),
            },
          ),
        ],
      );
      expect(overriddenFalse.effectiveSupportsVision, isFalse);

      expect(noCache.effectiveContextWindowTokens, 256000);
      expect(noCache.compressTriggerTokens, 217600);
      final configured = noCache.copyWith(
        providers: <AiChatProviderProfile>[
          noCache.activeProvider.copyWith(
            modelProfiles: const <String, AiModelProfile>{
              'm1': AiModelProfile(modelId: 'm1', contextWindowTokens: 128000),
            },
          ),
        ],
      );
      expect(configured.effectiveContextWindowTokens, 128000);
      expect(configured.compressTriggerTokens, 108800);
      final defaultProfile = configured.copyWith(
        providers: <AiChatProviderProfile>[
          configured.activeProvider.copyWith(
            modelProfiles: const <String, AiModelProfile>{
              'm1': AiModelProfile(modelId: 'm1'),
            },
          ),
        ],
      );
      expect(defaultProfile.effectiveContextWindowTokens, 256000);
      expect(defaultProfile.compressTriggerTokens, 217600);
    });
  });

  group('AiSettingsRepository 密钥隔离与安全存储', () {
    test('对话与生图密钥独立键、明文不落盘与安全存储降级纯内存', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = _newRepository(assetStore, secretStore: secretStore);
      await repo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://shared.example.com/v1/chat/completions',
            modelId: 'gpt-4.1',
          ),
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

      final fallbackStore = _newAssetStore();
      final failingSecrets = MemoryAiSecretStore(failOperations: true);
      final fallbackRepo = _newRepository(
        fallbackStore,
        secretStore: failingSecrets,
      );
      await fallbackRepo.saveChatConfig(
        testChatConfig(testProvider(modelId: 'gpt-4.1')),
        newApiKey: 'memory-only-key',
      );
      expect(fallbackRepo.usingFallbackMemoryOnly, isTrue);
      expect(await fallbackRepo.readChatApiKey(), 'memory-only-key');
      expect(failingSecrets.values, isEmpty);
      final fallbackRaw = await fallbackStore.readLocalRecord(
        aiSettingsRecordUri,
      );
      expect(fallbackRaw, isNotNull);
      expect(utf8.decode(fallbackRaw!), isNot(contains('memory-only-key')));
      final anotherRepo = _newRepository(
        fallbackStore,
        secretStore: failingSecrets,
      );
      expect(await anotherRepo.readImageApiKey(), '');
      expect(await anotherRepo.readChatApiKey(), '');
      expect(anotherRepo.usingFallbackMemoryOnly, isTrue);
    });

    test('URL 规范化未变保留密钥与缓存，变化未传 Key 解绑，换 URL 传新 Key 重绑', () async {
      final assetStore = _newAssetStore();
      final secretStore = MemoryAiSecretStore();
      final repo = _newRepository(assetStore, secretStore: secretStore);
      const cache = ModelCapabilityCache(
        baseUrl: 'https://api.example.com/v1',
        modelId: 'gpt-4.1',
        authOk: true,
        toolsOk: true,
      );
      await repo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://api.example.com/v1/chat/completions',
            modelId: 'gpt-4.1',
            capabilityCache: cache,
          ),
        ),
        newApiKey: 'old-chat-key',
      );
      await repo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://api.example.com/v1/',
            modelId: 'gpt-4.1',
            capabilityCache: cache,
          ),
        ),
      );
      expect(await repo.readChatApiKey(), 'old-chat-key');
      expect((await repo.loadSettings()).chat.capabilityCache, cache);
      final versionAfterSameUrl = (await repo.loadSettings()).configVersion;

      await repo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://other.example.com/v1',
            modelId: 'gpt-4.1',
            capabilityCache: cache,
          ),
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

      await repo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'default',
            name: 'Default',
            baseUrl: 'https://third.example.com/v1',
            modelId: 'gpt-4.1',
            capabilityCache: cache,
          ),
        ),
        newApiKey: 'new-chat-key',
      );
      expect(await repo.readChatApiKey(), 'new-chat-key');
      expect((await repo.loadSettings()).chat.capabilityCache, isNull);
    });

    test('生图与对话换地址互不解绑对方密钥，clear 仅清理对应配置', () async {
      final assetStore = _newAssetStore();
      final repo = _newRepository(assetStore);
      await repo.saveChatConfig(
        testChatConfig(testProvider(modelId: 'gpt-4.1')),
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
        testChatConfig(
          testProvider(
            baseUrl: 'https://api2.example.com/v1',
            modelId: 'gpt-4.1',
          ),
        ),
      );
      expect(await repo.readChatApiKey(), '');
      expect(await repo.readImageApiKey(), '');

      final clearStore = _newAssetStore();
      final clearRepo = _newRepository(clearStore);
      await clearRepo.saveChatConfig(
        testChatConfig(testProvider(modelId: 'gpt-4.1')),
        newApiKey: 'clear-chat-key',
      );
      await clearRepo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'gpt-image-1',
        ),
        newApiKey: 'clear-image-key',
      );
      await clearRepo.clearChatConfig();
      var settings = await clearRepo.loadSettings();
      expect(settings.chat, const AiChatConfig());
      expect(await clearRepo.readChatApiKey(), '');
      expect(settings.image.enabled, isTrue);
      expect(await clearRepo.readImageApiKey(), 'clear-image-key');
      await clearRepo.clearImageConfig();
      settings = await clearRepo.loadSettings();
      expect(settings.image, const AiImageConfig());
      expect(await clearRepo.readImageApiKey(), '');
    });

    test('损坏记录回退默认配置与合并恢复同名供应商的密钥保留规则', () async {
      final corruptStore = _newAssetStore();
      await corruptStore.writeLocalRecord(
        aiSettingsRecordUri,
        Uint8List.fromList(utf8.encode('{not-json')),
      );
      final corruptRepo = _newRepository(corruptStore);
      expect(await corruptRepo.loadSettings(), const AiSettings());

      final changedRepo = _newRepository(_newAssetStore());
      await changedRepo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'p1',
            name: '旧网关',
            baseUrl: 'https://old.example.com/v1',
            modelId: 'm1',
          ),
        ),
        newApiKey: 'local-key',
      );
      await changedRepo.importSnapshot(
        settings: AiSettings(
          chat: testChatConfig(
            testProvider(
              id: 'p1',
              name: '新网关',
              baseUrl: 'https://new.example.com/v1',
              modelId: 'm1',
            ),
          ),
        ),
        providerApiKeys: const <String, String>{},
        imageApiKey: '',
        overwrite: false,
      );
      expect(await changedRepo.readProviderApiKey('p1'), '');
      final merged = await changedRepo.loadSettings();
      expect(
        merged.chat.providerById('p1')?.baseUrl,
        'https://new.example.com/v1',
      );

      final keptRepo = _newRepository(_newAssetStore());
      await keptRepo.saveChatConfig(
        testChatConfig(
          testProvider(
            id: 'p1',
            name: '网关',
            baseUrl: 'https://api.example.com/v1',
            modelId: 'm1',
          ),
        ),
        newApiKey: 'local-key',
      );
      await keptRepo.importSnapshot(
        settings: AiSettings(
          chat: testChatConfig(
            testProvider(
              id: 'p1',
              name: '网关',
              baseUrl: 'https://api.example.com:443/v1/',
              modelId: 'm1',
            ),
          ),
        ),
        providerApiKeys: const <String, String>{},
        imageApiKey: '',
        overwrite: false,
      );
      expect(await keptRepo.readProviderApiKey('p1'), 'local-key');
    });

    test('AssetStore.clearCache 保留 AI 设置记录', () async {
      final cache = MemoryCache();
      final store = AssetStore(cache: cache);
      addTearDown(store.close);
      final repo = _newRepository(store);
      await repo.saveChatConfig(
        testChatConfig(testProvider(modelId: 'gpt-test')),
        newApiKey: 'sk-keep-secret',
      );
      final otherUri = Uri.parse('https://example.com/should-be-cleared.bin');
      cache.data[otherUri] = Uint8List.fromList(<int>[1, 2, 3]);
      expect(await store.readLocalRecord(aiSettingsRecordUri), isNotNull);
      await store.clearCache();
      expect(await store.readLocalRecord(aiSettingsRecordUri), isNotNull);
      expect(cache.data.containsKey(aiSettingsRecordUri), isTrue);
      expect(cache.data.containsKey(otherUri), isFalse);
      final reloaded = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final settings = await reloaded.loadSettings();
      expect(settings.chat.baseUrl, 'https://api.example.com/v1');
      expect(settings.chat.modelId, 'gpt-test');
    });

    test('多供应商密钥完全隔离，修改单供应商 URL 仅解绑该供应商', () async {
      final assetStore = _newAssetStore();
      final secrets = MemoryAiSecretStore();
      final repo = _newRepository(assetStore, secretStore: secrets);
      final openai = testProvider(
        id: 'openai',
        name: 'OpenAI',
        baseUrl: 'https://api.openai.com/v1',
        modelId: 'gpt-4.1',
      );
      final claude = testProvider(
        id: 'claude',
        name: 'Claude',
        protocol: ChatApiProtocol.anthropicMessages,
        baseUrl: 'https://api.anthropic.com',
        modelId: 'claude-sonnet-4-5',
      );
      await repo.saveChatProvider(
        openai,
        newApiKey: 'openai-key',
        setActive: true,
      );
      await repo.saveChatProvider(claude, newApiKey: 'claude-key');
      expect(await repo.readProviderApiKey('openai'), 'openai-key');
      expect(await repo.readProviderApiKey('claude'), 'claude-key');
      expect(await repo.hasProviderApiKey('openai'), isTrue);
      expect(await repo.readProviderKeyStatuses(), <String, bool>{
        'openai': true,
        'claude': true,
      });
      await repo.setActiveChatProvider('claude', modelId: 'claude-sonnet-4-5');
      expect((await repo.loadSettings()).chat.activeProviderId, 'claude');
      expect(await repo.readProviderApiKey('openai'), 'openai-key');
      final movedOpenAi = openai.copyWith(
        baseUrl: 'https://new.example.com/v1',
      );
      await repo.saveChatProvider(movedOpenAi);
      expect(await repo.readProviderApiKey('openai'), '');
      expect(await repo.hasProviderApiKey('openai'), isFalse);
      expect(await repo.readProviderApiKey('claude'), 'claude-key');
      final loaded = (await repo.loadSettings()).chat;
      expect(
        loaded.providerById('openai')!.baseUrl,
        'https://new.example.com/v1',
      );
      expect(loaded.providerById('openai')!.capabilityCache, isNull);
      expect(
        secrets.values[AiSettingsRepository.chatProviderApiKeyKey('openai')],
        isNull,
      );
    });

    test('并发保存不同供应商串行化且互不覆盖', () async {
      final assetStore = _newAssetStore();
      final repo = _newRepository(assetStore);
      await repo.saveChatProvider(
        testProvider(id: 'a', baseUrl: 'https://a.example.com/v1'),
        newApiKey: 'key-a',
      );
      await Future.wait(<Future<void>>[
        repo.saveChatProvider(
          testProvider(id: 'b', baseUrl: 'https://b.example.com/v1'),
          newApiKey: 'key-b',
        ),
        repo.saveChatProvider(
          testProvider(id: 'c', baseUrl: 'https://c.example.com/v1'),
          newApiKey: 'key-c',
        ),
      ]);
      final config = (await repo.loadSettings()).chat;
      expect(config.providers.map((provider) => provider.id).toSet(), <String>{
        'a',
        'b',
        'c',
      });
      expect(await repo.readProviderApiKey('a'), 'key-a');
      expect(await repo.readProviderApiKey('b'), 'key-b');
      expect(await repo.readProviderApiKey('c'), 'key-c');
    });
  });

  test('供应商预设结构校验：唯一 ID、协议/分组覆盖与 requiresLanHttp', () {
    final ids = kChatProviderPresets.map((preset) => preset.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids, everyElement(isNotEmpty));
    final protocols = kChatProviderPresets.map((p) => p.protocol).toSet();
    expect(protocols, containsAll(ChatApiProtocol.values));
    final groups = kChatProviderPresets.map((p) => p.group).toSet();
    expect(groups, containsAll(ProviderPresetGroup.values));
    final lanPresets = kChatProviderPresets
        .where((preset) => preset.requiresLanHttp)
        .toList();
    expect(lanPresets, isNotEmpty);
    for (final preset in kChatProviderPresets) {
      expect(preset.name.trim(), isNotEmpty, reason: preset.id);
      expect(preset.description.trim(), isNotEmpty, reason: preset.id);
      if (preset.baseUrl.isNotEmpty) {
        expect(
          AiEndpointValidator.normalizeChatBaseUrl(
            preset.baseUrl,
            allowLanHttp: preset.requiresLanHttp,
          ).isValid,
          isTrue,
          reason: preset.id,
        );
      }
      final profile = preset.toProviderProfile();
      expect(profile.presetId, preset.id);
      expect(profile.protocol, preset.protocol);
      expect(profile.allowLanHttp, preset.requiresLanHttp);
      expect(profile.baseUrl, preset.baseUrl);
      expect(profile.activeModelId, preset.defaultModelId);
    }
    for (final preset in lanPresets) {
      expect(
        AiEndpointValidator.normalizeChatBaseUrl(
          preset.baseUrl,
          allowLanHttp: false,
        ).isValid,
        isFalse,
        reason: preset.id,
      );
    }
  });

  group('桌面 MCP 配置模型', () {
    test('默认值、作品授权便捷方法与不可变语义', () {
      const defaults = AiMcpConfig();
      expect(defaults.enabled, isFalse);
      expect(defaults.port, AiMcpConfig.defaultPort);
      expect(defaults.port, 38471);
      expect(defaults.authorizedProjectIds, isEmpty);
      expect(defaults.allowedImportDirs, isEmpty);
      expect(defaults.isProjectAuthorized('p1'), isFalse);

      final granted = defaults.withProjectGrant(' p1 ');
      expect(granted.isProjectAuthorized('p1'), isTrue);
      expect(granted.authorizedProjectIds, {'p1'});
      expect(defaults.isProjectAuthorized('p1'), isFalse);

      expect(defaults.withProjectGrant('  '), defaults);
      expect(defaults.withoutProjectGrant('missing'), defaults);
      final revoked = granted.withoutProjectGrant(' p1 ');
      expect(revoked.isProjectAuthorized('p1'), isFalse);
      expect(revoked, defaults);

      final withDirs = defaults.copyWith(
        allowedImportDirs: const [' /tmp/a ', '', '/tmp/a', '/tmp/b'],
      );
      expect(withDirs.allowedImportDirs, const ['/tmp/a', '/tmp/b']);
      expect(
        () => withDirs.allowedImportDirs.add('/tmp/c'),
        throwsUnsupportedError,
      );
      expect(
        () => withDirs.authorizedProjectIds.add('x'),
        throwsUnsupportedError,
      );

      final a = granted.copyWith(port: 0, enabled: true);
      final b = defaults
          .withProjectGrant('p1')
          .copyWith(port: 0, enabled: true);
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(granted));
    });

    test('端口合法性、非法反序列化回退与新旧 JSON 迁移', () {
      expect(AiMcpConfig.isValidPort(0), isTrue);
      expect(AiMcpConfig.isValidPort(1024), isTrue);
      expect(AiMcpConfig.isValidPort(38471), isTrue);
      expect(AiMcpConfig.isValidPort(65535), isTrue);
      for (final invalid in <int>[-1, 1, 1023, 65536, 70000]) {
        expect(AiMcpConfig.isValidPort(invalid), isFalse, reason: '$invalid');
      }

      for (final raw in <Object?>[-1, 1, 1023, 65536, '38471', null]) {
        final parsed = AiMcpConfig.fromJson(<String, Object?>{'port': raw});
        expect(parsed.port, AiMcpConfig.defaultPort, reason: '$raw');
      }
      expect(AiMcpConfig.fromJson(<String, Object?>{'port': 0}).port, 0);
      expect(AiMcpConfig.fromJson(null), const AiMcpConfig());
      expect(AiMcpConfig.fromJson('bad'), const AiMcpConfig());

      final config = const AiMcpConfig().copyWith(
        enabled: true,
        port: 45555,
        authorizedProjectIds: const {'p2', 'p1'},
        allowedImportDirs: const ['/tmp/a', '/tmp/b'],
      );
      final json = config.toJson();
      expect(json['enabled'], isTrue);
      expect(json['port'], 45555);
      expect(json['authorizedProjectIds'], <String>['p1', 'p2']);
      expect(json['allowedImportDirs'], const ['/tmp/a', '/tmp/b']);
      expect(json.containsKey('token'), isFalse);
      expect(json.containsKey('followFocus'), isFalse);
      expect(json.containsKey('allowImageReturn'), isFalse);
      expect(json.containsKey('authorizedProjects'), isFalse);
      expect(AiMcpConfig.fromJson(json), config);

      // 旧格式 authorizedProjects（Map）平滑迁移；损坏或未知类型条目跳过，不 fail-open。
      final migrated = AiMcpConfig.fromJson(<String, Object?>{
        'enabled': true,
        'port': 'bad',
        'followFocus': false,
        'allowImageReturn': false,
        'authorizedProjects': <String, Object?>{
          '': true,
          ' p1 ': true,
          'p2': <String, Object?>{'canWrite': false},
          'p3': <String, Object?>{'projectId': 'ignored'},
          'p4': 'bad',
          'p5': <String, Object?>{'canWrite': 'corrupted'},
          'p6': 42,
        },
        'allowedImportDirs': <Object?>[' /a ', '/a', '', 42, null],
      });
      expect(migrated.enabled, isTrue);
      expect(migrated.port, AiMcpConfig.defaultPort);
      expect(migrated.authorizedProjectIds, {'p1', 'p2', 'p3'});
      expect(migrated.isProjectAuthorized('p4'), isFalse);
      expect(migrated.isProjectAuthorized('p5'), isFalse);
      expect(migrated.isProjectAuthorized('p6'), isFalse);
      expect(migrated.allowedImportDirs, ['/a']);

      // 新格式存在时优先使用，忽略旧字段。
      final preferNew = AiMcpConfig.fromJson(<String, Object?>{
        'authorizedProjectIds': <Object?>[' p9 ', '', 42],
        'authorizedProjects': <String, Object?>{'old': true},
      });
      expect(preferNew.authorizedProjectIds, {'p9'});
      expect(preferNew.isProjectAuthorized('old'), isFalse);
    });

    test('AiSettings 兼容旧版缺少 mcp 字段且序列化不含令牌', () {
      final settings = AiSettings.fromJson(<String, Object?>{
        'configVersion': 3,
        'chat': <String, Object?>{'enabled': true},
        'image': <String, Object?>{'enabled': true},
      });
      expect(settings.mcp, const AiMcpConfig());
      expect(settings.mcp.port, 38471);
      expect(settings.configVersion, 3);

      final withMcp = settings.copyWith(
        mcp: settings.mcp.withProjectGrant('p1').copyWith(enabled: true),
      );
      final json = withMcp.toJson();
      expect(json['mcp'], isA<Map<String, Object?>>());
      expect(AiSettings.fromJson(json), withMcp);
      final legacyEnabled = AiSettings.fromJson(<String, Object?>{
        'mcp': <String, Object?>{
          'enabled': true,
          'followFocus': false,
          'allowImageReturn': false,
          'authorizedProjects': <String, Object?>{
            'p1': <String, Object?>{'canWrite': true},
          },
        },
      });
      expect(legacyEnabled.mcp.enabled, isTrue);
      expect(legacyEnabled.mcp.port, 38471);
      expect(legacyEnabled.mcp.authorizedProjectIds, {'p1'});
      expect(legacyEnabled.mcp.allowedImportDirs, isEmpty);
    });
  });

  group('MCP 配置持久化与备份', () {
    test('保存 MCP 配置持久化且不落盘令牌', () async {
      final assetStore = _newAssetStore();
      final repo = _newRepository(
        assetStore,
        secretStore: MemoryAiSecretStore(),
      );
      const config = AiMcpConfig(
        enabled: true,
        port: 41000,
        authorizedProjectIds: {'p1'},
        allowedImportDirs: ['/tmp/a'],
      );
      final saved = await repo.saveMcpConfig(config);
      expect(saved.mcp, config);
      expect(saved.configVersion, 1);
      final loaded = await repo.loadSettings();
      expect(loaded.mcp, config);

      final raw = await assetStore.readLocalRecord(aiSettingsRecordUri);
      expect(raw, isNotNull);
      final persisted = utf8.decode(raw!);
      expect(persisted, isNot(contains('token')));
      expect(
        (jsonDecode(persisted) as Map<String, Object?>)['mcp'],
        isA<Map<String, Object?>>(),
      );
    });

    test('updateMcpConfig 并发原子更新不丢失且 configVersion 递增', () async {
      final assetStore = _newAssetStore();
      final repo = _newRepository(
        assetStore,
        secretStore: MemoryAiSecretStore(),
      );
      await repo.saveMcpConfig(
        const AiMcpConfig(
          enabled: true,
          authorizedProjectIds: {'p2'},
          allowedImportDirs: ['/tmp/base'],
        ),
      );

      final results = await Future.wait<AiSettings>([
        repo.updateMcpConfig((c) => c.withProjectGrant('p1')),
        repo.updateMcpConfig((c) => c.withoutProjectGrant('p2')),
        repo.updateMcpConfig(
          (c) => c.copyWith(
            allowedImportDirs: <String>[...c.allowedImportDirs, '/tmp/a'],
          ),
        ),
        repo.updateMcpConfig((c) => c.copyWith(port: 41234)),
        repo.updateMcpConfig((c) => c.withProjectGrant('p3')),
      ]);

      final finalSettings = await repo.loadSettings();
      expect(finalSettings.mcp.enabled, isTrue);
      expect(finalSettings.mcp.authorizedProjectIds, {'p1', 'p3'});
      expect(finalSettings.mcp.allowedImportDirs, ['/tmp/base', '/tmp/a']);
      expect(finalSettings.mcp.port, 41234);
      expect(finalSettings.configVersion, 6);
      expect(results.map((s) => s.configVersion).toList(), [2, 3, 4, 5, 6]);
    });

    test('exportSnapshot 不导出 MCP 配置且 importSnapshot 保留本机 MCP 配置', () async {
      final assetStore = _newAssetStore();
      final repo = _newRepository(
        assetStore,
        secretStore: MemoryAiSecretStore(),
      );
      const localMcp = AiMcpConfig(
        enabled: true,
        port: 41234,
        authorizedProjectIds: {'local_p1'},
        allowedImportDirs: ['/local/assets'],
      );
      await repo.saveMcpConfig(localMcp);

      final exported = await repo.exportSnapshot();
      expect(exported.settings.mcp, localMcp);
      expect(exported.providerApiKeys.values, isNot(contains('local_p1')));
      expect(exported.imageApiKey, isNot(contains('local_p1')));

      final remoteSettings = AiSettings(
        chat: const AiChatConfig(
          enabled: true,
          activeProviderId: 'remote_p',
          providers: [
            AiChatProviderProfile(
              id: 'remote_p',
              name: '远端模型',
              baseUrl: 'https://example.com/v1',
              activeModelId: 'model-r',
            ),
          ],
        ),
        mcp: const AiMcpConfig(
          enabled: false,
          port: 50000,
          authorizedProjectIds: {'remote_p1'},
          allowedImportDirs: ['/remote/assets'],
        ),
        configVersion: 10,
      );

      await repo.importSnapshot(
        settings: remoteSettings,
        providerApiKeys: const {'remote_p': 'remote-key'},
        imageApiKey: 'remote-img-key',
        overwrite: true,
      );
      final afterOverwrite = await repo.loadSettings();
      expect(afterOverwrite.mcp, localMcp);
      expect(afterOverwrite.chat.activeProviderId, 'remote_p');

      await repo.importSnapshot(
        settings: remoteSettings.copyWith(configVersion: 20),
        providerApiKeys: const {},
        imageApiKey: '',
        overwrite: false,
      );
      final afterMerge = await repo.loadSettings();
      expect(afterMerge.mcp, localMcp);
    });
  });

  group('精简快速配置预设、autoEnableChat 与 models.dev 参数查询', () {
    test('快速配置预设仅暴露 DeepSeek、Kimi、智谱三家并包含已核对多模态与思考快照', () {
      expect(
        kQuickSetupProviderPresets.map((p) => p.id).toList(),
        <String>['deepseek', 'moonshot', 'zhipu'],
      );
      final deepseek = chatProviderPresetById('deepseek')!;
      expect(deepseek.tutorialUrl, kDeepSeekTutorialUrl);
      expect(deepseek.consoleUrl, isNotEmpty);
      expect(deepseek.defaultModelId, 'deepseek-flash');
      expect(deepseek.defaultProfileFor('deepseek-flash')?.supportsVision, isTrue);
      expect(
        deepseek.defaultProfileFor('deepseek-v4-pro')?.supportsVision,
        isFalse,
      );
      expect(
        deepseek.defaultProfileFor('deepseek-flash')?.reasoningEfforts,
        containsAll(<String>['low', 'high', 'max']),
      );

      final moonshot = chatProviderPresetById('moonshot')!;
      expect(moonshot.consoleUrl, isNotEmpty);
      expect(moonshot.defaultModelProfiles, isNotEmpty);
      expect(
        moonshot.defaultProfileFor('kimi-k3.2-flash')?.supportsVision,
        isTrue,
      );

      final zhipu = chatProviderPresetById('zhipu')!;
      expect(zhipu.consoleUrl, isNotEmpty);
      expect(zhipu.defaultProfileFor('glm-5.4')?.supportsVision, isTrue);
      expect(zhipu.defaultProfileFor('glm-5.3')?.supportsVision, isFalse);

      // includeDefaultModels 为 true 时会写入全部精简模型画像。
      final provider = deepseek.toProviderProfile(includeDefaultModels: true);
      expect(provider.modelProfiles.keys, containsAll(['deepseek-flash', 'deepseek-v4-pro']));
    });

    test('saveChatProvider 支持 autoEnableChat 原子开启总开关且默认不改变原值', () async {
      final store = _newAssetStore();
      final repo = _newRepository(store);
      await repo.loadSettings();
      expect(repo.current.chat.enabled, isFalse);

      final preset = chatProviderPresetById('deepseek')!;
      await repo.saveChatProvider(
        preset.toProviderProfile(includeDefaultModels: true),
        newApiKey: 'sk-ds-1',
        setActive: true,
      );
      expect((await repo.loadSettings()).chat.enabled, isFalse);

      await repo.saveChatProvider(
        preset.toProviderProfile(includeDefaultModels: true),
        newApiKey: 'sk-ds-2',
        setActive: true,
        autoEnableChat: true,
      );
      final loaded = await repo.loadSettings();
      expect(loaded.chat.enabled, isTrue);
      expect(loaded.chat.activeProviderId, 'deepseek');
      expect(await repo.readProviderApiKey('deepseek'), 'sk-ds-2');
    });

    test('ModelsDevCatalogService 支持精确与中转站前缀归一化匹配、缓存、超时与自定义字段保护', () async {
      var requests = 0;
      final mockPayload = jsonEncode({
        'deepseek': {
          'models': {
            'deepseek-v4-pro': {
              'id': 'deepseek-v4-pro',
              'name': 'DeepSeek V4 Pro',
              'modalities': {
                'input': ['text'],
                'output': ['text'],
              },
              'reasoning': true,
              'reasoning_options': [
                {'type': 'toggle'},
                {
                  'type': 'effort',
                  'values': ['low', 'high', 'max'],
                },
              ],
              'limit': {'context': 1048576, 'output': 393216},
            },
          },
        },
        'openai': {
          'models': {
            'gpt-6': {
              'id': 'gpt-6',
              'name': 'GPT-6',
              'modalities': {
                'input': ['text', 'image'],
                'output': ['text'],
              },
              'reasoning': true,
              'reasoning_options': [
                {
                  'type': 'effort',
                  'values': ['default', 'low', 'medium', 'high'],
                },
              ],
              'limit': {'context': 1050000, 'output': 128000},
            },
          },
        },
      });

      final service = ModelsDevCatalogService(
        clientFactory: () => MockClient((request) async {
          requests++;
          return http.Response(
            mockPayload,
            200,
            headers: const {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );

      final exact = await service.lookupModel(
        'deepseek-v4-pro',
        providerPresetId: 'deepseek',
      );
      expect(exact.found, isTrue);
      expect(exact.matchedProviderId, 'deepseek');
      expect(exact.profile!.supportsVision, isFalse);
      expect(exact.profile!.supportsThinking, isTrue);
      expect(exact.profile!.reasoningEfforts, ['low', 'high', 'max']);
      expect(exact.profile!.contextWindowTokens, 1048576);
      expect(exact.profile!.maxOutputTokens, 393216);

      // 中转站前缀 + 标签后缀归一化匹配，且命中内存缓存不重复请求。
      final relay = await service.lookupModel('openai/gpt-6:free');
      expect(relay.found, isTrue);
      expect(relay.matchedProviderId, 'openai');
      expect(relay.profile!.modelId, 'openai/gpt-6:free');
      expect(relay.profile!.supportsVision, isTrue);
      expect(relay.profile!.reasoningEfforts, ['low', 'medium', 'high']);
      expect(requests, 1);

      // 未匹配模型返回温和错误提示而非抛异常。
      final missing = await service.lookupModel('unknown-model-xyz');
      expect(missing.found, isFalse);
      expect(missing.error, contains('未匹配到'));

      // 合并保护用户手动修改字段。
      final merged = ModelsDevCatalogService.mergeProfile(
        current: const AiModelProfile(
          modelId: 'deepseek-v4-pro',
          supportsVision: true,
          contextWindowTokens: 64000,
        ),
        fetched: exact.profile!,
        userModifiedFields: const {
          ModelProfileField.supportsVision,
          ModelProfileField.contextWindowTokens,
        },
      );
      expect(merged.profile.supportsVision, isTrue);
      expect(merged.profile.contextWindowTokens, 64000);
      expect(merged.profile.supportsThinking, isTrue);
      expect(merged.profile.reasoningEfforts, ['low', 'high', 'max']);
      expect(merged.profile.maxOutputTokens, 393216);
      expect(
        merged.skippedCustomFields,
        containsAll([
          ModelProfileField.supportsVision,
          ModelProfileField.contextWindowTokens,
        ]),
      );

      // 超时返回错误提示而非抛异常。
      final slowService = ModelsDevCatalogService(
        timeout: const Duration(milliseconds: 20),
        clientFactory: () => MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 80));
          return http.Response('{}', 200);
        }),
      );
      final timedOut = await slowService.lookupModel('gpt-6');
      expect(timedOut.found, isFalse);
      expect(timedOut.error, contains('超时'));
    });
  });
}

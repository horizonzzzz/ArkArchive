import 'dart:convert';

import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show CapabilityProbeResult, DiscoveredModelInfo;
import 'package:arknights_story_player/story_editor/agent/models_dev_catalog.dart';
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

void main() {
  testWidgets('对话空态展示引导，新增弹窗支持预设、URL 预览与 Ollama 局域网风险提示', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings();
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('ai-settings-add-provider')), findsOneWidget);
    expect(find.textContaining('尚未添加对话供应商'), findsOneWidget);

    await tapKey(tester, 'ai-settings-add-provider');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);

    // Anthropic 预设不会拼出 /v1/v1。
    await tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic Claude').last);
    await tester.pumpAndSettle();
    expect(inputText(tester, 'ai-provider-editor-name'), 'Anthropic Claude');
    expect(
      inputText(tester, 'ai-provider-editor-url'),
      'https://api.anthropic.com',
    );
    expect(
      find.textContaining('实际请求地址：https://api.anthropic.com/v1/messages'),
      findsOneWidget,
    );
    expect(find.textContaining('/v1/v1'), findsNothing);

    // Gemini 预设展示协议实际地址。
    await tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Gemini').last);
    await tester.pumpAndSettle();
    expect(
      inputText(tester, 'ai-provider-editor-url'),
      'https://generativelanguage.googleapis.com/v1beta',
    );
    final actualUrl = tester.widget<Text>(
      find.byKey(const Key('ai-provider-editor-actual-url')),
    );
    expect(actualUrl.data, contains('generativelanguage.googleapis.com'));
    expect(actualUrl.data, isNot(contains('/v1/v1')));
    expect(actualUrl.data, contains('/v1beta/models'));

    // Ollama 预设要求本地 HTTP，自动打开开关并展示明文风险。
    await tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ollama 本地模型').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<AkSwitch>(
            find.byKey(const Key('ai-provider-editor-allow-lan')),
          )
          .value,
      isTrue,
    );
    expect(
      find.byKey(const Key('ai-provider-editor-plaintext-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('明文传输'), findsWidgets);

    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsNothing);
    final provider = settings.chat.effectiveProviders.single;
    expect(provider.name, 'Ollama 本地模型');
    expect(provider.protocol, ChatApiProtocol.openaiCompletions);
    expect(provider.baseUrl, 'http://127.0.0.1:11434/v1');
    expect(provider.allowLanHttp, isTrue);
    expect(settings.chat.activeProviderId, provider.id);
    expect(find.text('Ollama 本地模型'), findsOneWidget);
    expect(find.text('未保存密钥'), findsNothing);
    expect(find.text('已保存密钥'), findsNothing);
    expect(find.text('使用中'), findsOneWidget);
  });

  testWidgets('生图密钥清除保持独立，供应商编辑弹窗可单独清除该供应商密钥', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var imageCleared = 0;
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: '主网关',
            baseUrl: 'https://api.example.com/v1',
            activeModelId: 'm1',
          ),
        ],
      ),
      image: AiImageConfig(
        enabled: true,
        baseUrl: 'https://img.example.com/v1',
      ),
    );
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            providerKeyStatuses: const {'p1': true},
            imageApiKeyConfigured: true,
            onClearImageApiKey: () => imageCleared++,
          ),
        ),
      ),
    );

    // 供应商卡片不再堆砌「已保存密钥」冗余标签，生图区域保持独立提示。
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p1')),
        matching: find.text('已保存密钥'),
      ),
      findsNothing,
    );
    expect(find.text('图片密钥已保存'), findsOneWidget);
    await tapKey(tester, 'ai-settings-clear-image-key');
    expect(imageCleared, 1);

    await tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();
    expect(find.text('已保存密钥'), findsOneWidget);
    await tapKey(tester, 'ai-provider-editor-clear-key');
    expect(find.text('密钥将在保存后清除'), findsOneWidget);
    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p1')),
        matching: find.text('未保存密钥'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('多供应商卡片支持协议筛选、一键热切换、模型快切、复制与删除确认', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: 'OpenAI 主线路',
            protocol: ChatApiProtocol.openaiCompletions,
            baseUrl: 'https://api.openai.com/v1',
            activeModelId: 'gpt-4o-mini',
            modelProfiles: {
              'gpt-4o-mini': AiModelProfile(modelId: 'gpt-4o-mini'),
              'gpt-4o': AiModelProfile(modelId: 'gpt-4o'),
            },
          ),
          AiChatProviderProfile(
            id: 'p2',
            name: 'Anthropic 备用',
            protocol: ChatApiProtocol.anthropicMessages,
            baseUrl: 'https://api.anthropic.com',
            activeModelId: 'claude-sonnet',
            modelProfiles: {
              'claude-sonnet': AiModelProfile(modelId: 'claude-sonnet'),
              'claude-haiku': AiModelProfile(modelId: 'claude-haiku'),
            },
          ),
        ],
      ),
    );
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('ai-provider-card-p1')), findsOneWidget);
    expect(find.byKey(const Key('ai-provider-card-p2')), findsOneWidget);
    expect(find.text('全部（2）'), findsOneWidget);

    // 按协议筛选（下拉）。
    await tapKey(tester, 'ai-settings-protocol-filter');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic（1）').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-provider-card-p1')), findsNothing);
    expect(find.byKey(const Key('ai-provider-card-p2')), findsOneWidget);
    await tapKey(tester, 'ai-settings-protocol-filter');
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部（2）').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-provider-card-p1')), findsOneWidget);

    // 一键热切换激活供应商。
    await tapKey(tester, 'ai-provider-activate-p2');
    expect(settings.chat.activeProviderId, 'p2');
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p2')),
        matching: find.text('使用中'),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('ai-provider-activate-p2')), findsNothing);

    // 模型快切菜单。
    await tapKey(tester, 'ai-provider-model-menu-p2');
    await tester.pumpAndSettle();
    await tester.tap(find.text('claude-haiku').last);
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p2')?.activeModelId, 'claude-haiku');

    // 复制生成唯一 ID 且不携带能力缓存与密钥。
    await tapKey(tester, 'ai-provider-duplicate-p1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNotNull);
    expect(settings.chat.providerById('p1_copy_1')?.name, 'OpenAI 主线路 副本');
    await tapKey(tester, 'ai-provider-duplicate-p1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_2'), isNotNull);

    // 删除需要二次确认。
    await tapKey(tester, 'ai-provider-delete-p1_copy_1');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.textContaining('确定删除供应商'), findsOneWidget);
    await tapKey(tester, 'ai-provider-delete-cancel-p1_copy_1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNotNull);

    await tapKey(tester, 'ai-provider-delete-p1_copy_1');
    await tester.pumpAndSettle();
    await tapKey(tester, 'ai-provider-delete-confirm-p1_copy_1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNull);
  });

  testWidgets('高级兼容参数支持编辑并持久化回 settings', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: 'Claude 代理',
            protocol: ChatApiProtocol.anthropicMessages,
            baseUrl: 'https://api.anthropic.com',
            activeModelId: 'claude-sonnet',
            modelProfiles: {
              'claude-sonnet': AiModelProfile(modelId: 'claude-sonnet'),
            },
          ),
        ],
      ),
    );
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();

    // 兼容区默认收起。
    expect(
      find.byKey(const Key('ai-provider-editor-auth-header')),
      findsNothing,
    );
    final accordion = find.byKey(const Key('ai-provider-editor-compat'));
    await tester.ensureVisible(accordion);
    await tester.tap(find.text('高级兼容参数'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('ai-provider-editor-auth-header')),
      findsOneWidget,
    );

    await tapKey(tester, 'ai-provider-editor-auth-header');
    await tester.pumpAndSettle();
    await tester.tap(find.text('x-api-key').last);
    await tester.pumpAndSettle();

    await tapKey(tester, 'ai-provider-editor-thinking-wire');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic adaptive effort').last);
    await tester.pumpAndSettle();

    await tapKey(tester, 'ai-provider-editor-strip-beta');
    await enterKey(
      tester,
      'ai-provider-editor-custom-headers',
      'Authorization: Bearer hidden-token\nHost: evil.example.com',
    );
    expect(
      find.byKey(const Key('ai-provider-editor-header-risk-warning')),
      findsOneWidget,
    );

    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    final provider = settings.chat.providerById('p1')!;
    expect(provider.compat.authHeaderMode, ChatAuthHeaderMode.xApiKey);
    expect(
      provider.compat.thinkingWireMode,
      ThinkingWireMode.anthropicAdaptiveEffort,
    );
    expect(provider.compat.stripAnthropicDefaultBeta, isTrue);
    expect(provider.compat.customHeaders['Authorization'], isNotNull);
    expect(provider.compat.customHeaders.containsKey('Host'), isFalse);
  });

  testWidgets('测试并保存失败时停留在弹窗并提示脱敏错误', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(chat: AiChatConfig(enabled: true));
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onTestChatProvider:
                (
                  provider, {
                  apiKey,
                  saveOnPass = false,
                  setActive = false,
                  autoEnableChat = false,
                }) async => CapabilityProbeResult(
                      baseUrl: provider.baseUrl,
                      resolvedModel: provider.activeModelId,
                      authOk: false,
                      toolsOk: false,
                      visionOk: false,
                      errorSummary: '鉴权失败：Bearer sk-secret-should-hide',
                      testedAt: DateTime.utc(2026, 12, 28),
                    ),
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-settings-add-provider');
    await tester.pumpAndSettle();
    await enterKey(tester, 'ai-provider-editor-name', '失败网关');
    await enterKey(
      tester,
      'ai-provider-editor-url',
      'https://api.example.com/v1',
    );
    await enterKey(
      tester,
      'ai-provider-editor-api-key',
      'sk-secret-should-hide',
    );
    await tapKey(tester, 'ai-provider-editor-test-and-save');
    await tester.pumpAndSettle();

    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.byKey(const Key('ai-provider-editor-error')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-editor-error')),
        matching: find.textContaining('sk-secret-should-hide'),
      ),
      findsNothing,
    );
    expect(settings.chat.effectiveProviders, isEmpty);
  });

  testWidgets('单卡测试写入能力缓存与延迟，且不切换当前激活供应商', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: '主线路',
            baseUrl: 'https://api.example.com/v1',
            activeModelId: 'm1',
          ),
          AiChatProviderProfile(
            id: 'p2',
            name: '备用线路',
            protocol: ChatApiProtocol.openaiResponses,
            baseUrl: 'https://backup.example.com/v1',
            activeModelId: 'm2',
          ),
        ],
      ),
    );
    AiChatProviderProfile? testedProvider;
    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onTestChatProvider:
                (
                  provider, {
                  apiKey,
                  saveOnPass = false,
                  setActive = false,
                  autoEnableChat = false,
                }) async {
              testedProvider = provider;
              return CapabilityProbeResult(
                baseUrl: provider.baseUrl,
                resolvedModel: provider.activeModelId,
                authOk: true,
                toolsOk: true,
                visionOk: false,
                latencyMs: 42,
                testedAt: DateTime.utc(2026, 12, 28),
              );
            },
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-provider-test-p2');
    await tester.pumpAndSettle();
    expect(testedProvider?.id, 'p2');
    expect(settings.chat.activeProviderId, 'p1');
    final tested = settings.chat.providerById('p2')!;
    expect(tested.capabilityCache?.authOk, isTrue);
    expect(tested.capabilityCache?.protocol, ChatApiProtocol.openaiResponses);
    expect(tested.capabilityCache?.toolsOk, isTrue);
    expect(tested.capabilityCache?.visionOk, isFalse);
    expect(tested.lastLatencyMs, 42);
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p2')),
        matching: find.text('42ms'),
      ),
      findsOneWidget,
    );
    // 正常态不显示「鉴权通过」「支持工具调用」等冗余文字标签，改为紧凑能力图标。
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p2')),
        matching: find.text('鉴权通过'),
      ),
      findsNothing,
    );
    expect(
      find.byKey(const Key('ai-provider-cap-tools-p2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-provider-cap-vision-p2')),
      findsNothing,
    );
  });

  testWidgets('生成测试图必须先弹出二次确认弹窗，确认后才触发回调', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var generated = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
        AiSettingsPanel(
          settings: const AiSettings(
            image: AiImageConfig(
              enabled: true,
              baseUrl: 'https://api.example.com/v1',
              modelId: 'img-model',
            ),
          ),
          onChanged: (_) {},
          generateTestImagePrompt: '测试提示词：蓝色方块',
          onGenerateTestImage: (_, {imageApiKey}) => generated++,
        ),
      ),
    );

    // 未确认前不触发。
    await tapKey(tester, 'ai-settings-generate-test-image');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.textContaining('测试提示词：蓝色方块'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AkDialog),
        matching: find.textContaining('可能产生费用'),
      ),
      findsOneWidget,
    );
    expect(generated, 0);

    await tapKey(tester, 'ai-settings-generate-test-cancel');
    await tester.pumpAndSettle();
    expect(generated, 0);

    await tapKey(tester, 'ai-settings-generate-test-image');
    await tester.pumpAndSettle();
    await tapKey(tester, 'ai-settings-generate-test-confirm');
    await tester.pumpAndSettle();
    expect(generated, 1);
  });

  testWidgets('编辑供应商获取模型并导入：保留已有配置且自动预填上下文上限', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: '已有网关',
            baseUrl: 'https://api.example.com/v1',
            activeModelId: 'existing-model',
            modelProfiles: {
              'existing-model': AiModelProfile(
                modelId: 'existing-model',
                supportsVision: false,
                supportsThinking: true,
                reasoningEfforts: ['high'],
                reasoningEffort: 'high',
              ),
            },
          ),
        ],
      ),
    );
    var fetchCalls = 0;

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onFetchProviderModels: (provider, {apiKey}) async {
              fetchCalls++;
              return const [
                DiscoveredModelInfo(
                  id: 'existing-model',
                  supportsVision: true,
                  supportsThinking: false,
                  contextWindowTokens: 64000,
                ),
                DiscoveredModelInfo(
                  id: 'vision-reasoner',
                  displayName: 'Vision Reasoner',
                  supportsVision: true,
                  supportsThinking: true,
                  contextWindowTokens: 128000,
                ),
                DiscoveredModelInfo(
                  id: 'text-fast',
                  supportsVision: false,
                  supportsThinking: false,
                ),
              ];
            },
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();
    await tapKey(tester, 'ai-settings-fetch-models');
    await tester.pumpAndSettle();
    expect(fetchCalls, 1);
    expect(find.byType(AkDialog), findsWidgets);
    expect(find.text('已添加'), findsOneWidget);

    await enterKey(tester, 'ai-model-picker-search', 'reasoner');
    expect(find.text('vision-reasoner'), findsOneWidget);
    expect(find.text('text-fast'), findsNothing);

    await tapKey(tester, 'ai-model-picker-item-vision-reasoner');
    await tapKey(tester, 'ai-model-picker-import-and-use');
    await tester.pumpAndSettle();
    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();

    final provider = settings.chat.providerById('p1')!;
    expect(provider.activeModelId, 'vision-reasoner');
    // 原有模型配置保留不被覆盖。
    final kept = provider.modelProfiles['existing-model']!;
    expect(kept.supportsVision, isFalse);
    expect(kept.supportsThinking, isTrue);
    expect(kept.reasoningEfforts, ['high']);
    expect(kept.reasoningEffort, 'high');
    expect(kept.contextWindowTokens, isNull);
    // 新导入模型继承元数据能力与上下文上限。
    final added = provider.modelProfiles['vision-reasoner']!;
    expect(added.displayName, 'Vision Reasoner');
    expect(added.supportsVision, isTrue);
    expect(added.supportsThinking, isTrue);
    expect(added.contextWindowTokens, 128000);
  });

  testWidgets('编辑弹窗支持手填模型、思考强度/预算、最大输出与上下文上限', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: '自定义网关',
            baseUrl: 'https://api.example.com/v1',
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();

    await enterKey(tester, 'ai-settings-chat-model', 'my-custom-model');
    await tapKey(tester, 'ai-settings-add-model');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('ai-model-profile-my-custom-model')),
      findsOneWidget,
    );
    // 模型头部不再展示上下文数字徽章，改为紧凑能力图标（默认支持图片、不支持思考）。
    expect(
      find.byKey(const Key('ai-model-profile-context-badge-my-custom-model')),
      findsNothing,
    );
    expect(find.textContaining('上下文 默认'), findsNothing);
    expect(
      find.byKey(const Key('ai-model-profile-cap-vision-my-custom-model')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-model-profile-cap-thinking-my-custom-model')),
      findsNothing,
    );

    await tapKey(tester, 'ai-model-profile-vision-my-custom-model');
    await tapKey(tester, 'ai-model-profile-thinking-my-custom-model');
    expect(
      find.byKey(const Key('ai-model-profile-cap-vision-my-custom-model')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('ai-model-profile-cap-thinking-my-custom-model')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-model-profile-effort-my-custom-model')),
      findsOneWidget,
    );

    // 逐个录入时会去除首尾空白。
    await enterKey(
      tester,
      'ai-model-profile-efforts-input-my-custom-model',
      ' high ',
    );
    await tapKey(tester, 'ai-model-profile-efforts-add-my-custom-model');
    // 逗号批量录入并保序去重。
    await enterKey(
      tester,
      'ai-model-profile-efforts-input-my-custom-model',
      'low, high，medium',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    await tapKey(tester, 'ai-model-profile-effort-my-custom-model');
    await tester.pumpAndSettle();
    await tester.tap(find.text('high').last);
    await tester.pumpAndSettle();

    // 删除已选中的芯片时自动回退到自动（不传）。
    final chip = find.byKey(
      const Key('ai-model-profile-effort-chip-my-custom-model-high'),
    );
    await tester.ensureVisible(chip);
    await tester.tap(
      find.descendant(of: chip, matching: find.byIcon(Icons.close)),
    );
    await tester.pump();

    await enterKey(
      tester,
      'ai-model-profile-thinking-budget-input-my-custom-model',
      '8192',
    );
    await enterKey(
      tester,
      'ai-model-profile-max-output-input-my-custom-model',
      '2048',
    );

    await enterKey(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      '150000',
    );
    await enterKey(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      'abc',
    );
    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.textContaining('无效的上下文上限'), findsOneWidget);
    expect(settings.chat.providerById('p1')?.modelProfiles, isEmpty);

    await enterKey(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      '128K',
    );
    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    final provider = settings.chat.providerById('p1')!;
    final profile = provider.modelProfiles['my-custom-model']!;
    expect(provider.activeModelId, 'my-custom-model');
    expect(profile.supportsVision, isFalse);
    expect(profile.supportsThinking, isTrue);
    expect(profile.reasoningEfforts, ['low', 'medium']);
    expect(profile.reasoningEffort, '');
    expect(profile.thinkingBudgetTokens, 8192);
    expect(profile.maxOutputTokens, 2048);
    expect(profile.contextWindowTokens, 128000);
  });

  testWidgets('图片区块展示状态、接口地址、独立密钥提示与高级参数', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      image: AiImageConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
        modelId: 'gpt-image-1',
        status: ImageServiceStatus.configured,
      ),
    );

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    expect(find.textContaining('留空则使用对话密钥'), findsNothing);
    expect(find.byKey(const Key('ai-settings-image-status')), findsOneWidget);
    expect(find.text('已配置'), findsOneWidget);
    // 接口预览收进感叹号说明浮层。
    expect(
      find.textContaining('https://api.example.com/v1/images/generations'),
      findsNothing,
    );
    await tapKey(tester, 'ai-settings-image-url-help');
    await tester.pumpAndSettle();
    expect(
      find.textContaining('文生图：https://api.example.com/v1/images/generations'),
      findsOneWidget,
    );
    expect(
      find.textContaining('参考图编辑：https://api.example.com/v1/images/edits'),
      findsOneWidget,
    );
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    // 高级参数默认收起。
    expect(
      find.byKey(const Key('ai-settings-image-supports-edits')),
      findsNothing,
    );
    await tester.ensureVisible(find.text('高级参数'));
    await tester.tap(find.text('高级参数'));
    await tester.pumpAndSettle();

    await tapKey(tester, 'ai-settings-image-supports-edits');
    expect(settings.image.supportsEdits, isTrue);
    await tapKey(tester, 'ai-settings-image-transparent-background');
    expect(settings.image.supportsTransparentBackground, isFalse);

    await tapKey(tester, 'ai-settings-image-response-format');
    await tester.pumpAndSettle();
    await tester.tap(find.text('不发送').last);
    await tester.pumpAndSettle();
    expect(settings.image.sendResponseFormat, isNull);
    expect(find.byKey(const Key('ai-settings-image-dirty')), findsOneWidget);

    // 统一保存后才一次性落盘。
    await tapKey(tester, 'ai-settings-save-image-config');
    await tester.pumpAndSettle();
    expect(settings.image.supportsEdits, isFalse);
    expect(settings.image.supportsTransparentBackground, isTrue);
    expect(settings.image.sendResponseFormat, isFalse);
    expect(find.byKey(const Key('ai-settings-image-dirty')), findsNothing);
    // 生图区块获取模型打开可搜索单选弹窗并回填模型 ID，切换地址时清空缓存。
    settings = const AiSettings(
      image: AiImageConfig(
        enabled: true,
        baseUrl: 'https://img.example.com/v1',
        modelId: 'old-img-model',
      ),
    );
    var fetchCalls = 0;
    String? passedKey;

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onFetchImageModels: (_, {imageApiKey}) async {
              fetchCalls++;
              passedKey = imageApiKey;
              return const [
                DiscoveredModelInfo(
                  id: 'gpt-4o',
                  displayName: 'GPT-4o',
                  supportsVision: true,
                ),
                DiscoveredModelInfo(
                  id: 'flux-pro-1.1',
                  displayName: 'Flux Pro',
                ),
                DiscoveredModelInfo(id: 'old-img-model'),
              ];
            },
          ),
        ),
      ),
    );

    // 不再渲染无搜索下拉框。
    expect(
      find.byKey(const Key('ai-settings-image-model-select')),
      findsNothing,
    );
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsNothing,
    );

    await enterKey(tester, 'ai-settings-image-api-key', 'sk-img-key');
    await tapKey(tester, 'ai-settings-fetch-image-models');
    await tester.pumpAndSettle();

    expect(fetchCalls, 1);
    expect(passedKey, 'sk-img-key');
    final dialog = find.byType(AkDialog);
    expect(dialog, findsOneWidget);
    // 展示服务返回的全部模型（含非典型命名）。
    expect(
      find.descendant(of: dialog, matching: find.text('gpt-4o')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('flux-pro-1.1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('old-img-model')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('当前')),
      findsOneWidget,
    );

    await enterKey(tester, 'ai-image-model-picker-search', 'flux');
    expect(
      find.descendant(of: dialog, matching: find.text('flux-pro-1.1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('gpt-4o')),
      findsNothing,
    );

    await tapKey(tester, 'ai-image-model-picker-item-flux-pro-1.1');
    await tapKey(tester, 'ai-image-model-picker-confirm');
    await tester.pumpAndSettle();

    // 选择模型先写入本地草稿，统一保存后才落盘。
    expect(settings.image.modelId, 'old-img-model');
    expect(
      find.byKey(const Key('ai-settings-save-image-config')),
      findsOneWidget,
    );
    await tapKey(tester, 'ai-settings-save-image-config');
    await tester.pumpAndSettle();
    expect(settings.image.modelId, 'flux-pro-1.1');
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsOneWidget,
    );
    expect(find.text('从列表选择（3）'), findsOneWidget);
    // 切换生图服务地址后，清空旧服务的候选列表。
    await enterKey(
      tester,
      'ai-settings-image-url',
      'https://other-img.example.com/v1',
    );
    await tester.pump();
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsNothing,
    );
  });

  testWidgets('快速配置弹窗支持三家官方平台、多模态标签、误贴网址引导、刷新模型与验证后自动启用', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings();
    final openedUrls = <Uri>[];
    var capturedAutoEnable = false;
    var capturedSetActive = false;
    String? capturedKey;

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onOpenExternalLink: (uri) => openedUrls.add(uri),
            onFetchProviderModels: (provider, {apiKey}) async => const [
              DiscoveredModelInfo(id: 'deepseek-flash'),
              DiscoveredModelInfo(id: 'deepseek-v4-pro'),
              DiscoveredModelInfo(
                id: 'deepseek-custom-new',
                supportsVision: false,
              ),
            ],
            onTestChatProvider:
                (
                  provider, {
                  apiKey,
                  saveOnPass = false,
                  setActive = false,
                  autoEnableChat = false,
                }) async {
                  capturedAutoEnable = autoEnableChat;
                  capturedSetActive = setActive;
                  capturedKey = apiKey;
                  return CapabilityProbeResult(
                    baseUrl: provider.baseUrl,
                    resolvedModel: provider.activeModelId,
                    authOk: true,
                    toolsOk: true,
                    visionOk: true,
                    latencyMs: 31,
                    testedAt: DateTime.utc(2027, 1, 1),
                  );
                },
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('ai-settings-empty-guide')), findsOneWidget);
    await tapKey(tester, 'ai-settings-quick-setup');
    await tester.pumpAndSettle();

    // 仅展示三家精简平台，且 DeepSeek 带 B 站教程外链。
    expect(find.byKey(const Key('quick-ai-platform-deepseek')), findsOneWidget);
    expect(find.byKey(const Key('quick-ai-platform-moonshot')), findsOneWidget);
    expect(find.byKey(const Key('quick-ai-platform-zhipu')), findsOneWidget);
    expect(find.byKey(const Key('quick-ai-platform-openai')), findsNothing);
    await tapKey(tester, 'quick-ai-setup-tutorial');
    expect(openedUrls, [Uri.parse(kDeepSeekTutorialUrl)]);

    // 模型下拉清晰标注「支持图片 / 纯文本」Tag。
    await tapKey(tester, 'quick-ai-setup-model-trigger');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('quick-ai-model-option-deepseek-flash')),
        matching: find.text('支持图片'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('quick-ai-model-option-deepseek-v4-pro')),
        matching: find.text('纯文本'),
      ),
      findsOneWidget,
    );
    await tapKey(tester, 'quick-ai-model-option-deepseek-v4-pro');
    await tester.pumpAndSettle();
    expect(find.textContaining('纯文本模型'), findsOneWidget);

    // 误贴网址不报红错，引导前往专业配置。
    await enterKey(
      tester,
      'quick-ai-setup-api-key',
      'https://relay.example.com/v1',
    );
    expect(find.byKey(const Key('quick-ai-setup-url-hint')), findsOneWidget);

    // 粘贴合法 Key（含 Bearer 前缀自动规整）并刷新模型列表。
    await enterKey(tester, 'quick-ai-setup-api-key', 'Bearer sk-ds-live-123');
    expect(find.byKey(const Key('quick-ai-setup-url-hint')), findsNothing);
    await tapKey(tester, 'quick-ai-setup-refresh-models');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('quick-ai-model-option-deepseek-custom-new')),
      findsOneWidget,
    );
    await tapKey(tester, 'quick-ai-model-option-deepseek-flash');
    await tester.pumpAndSettle();

    await tapKey(tester, 'quick-ai-setup-submit');
    await tester.pumpAndSettle();

    expect(find.byType(AkDialog), findsNothing);
    expect(capturedAutoEnable, isTrue);
    expect(capturedSetActive, isTrue);
    expect(capturedKey, 'sk-ds-live-123');
    expect(settings.chat.enabled, isTrue);
    expect(settings.chat.activeProvider.presetId, 'deepseek');
    expect(settings.chat.activeProvider.activeModelId, 'deepseek-flash');
    expect(
      settings.chat.activeProvider.modelProfiles['deepseek-flash']
          ?.supportsVision,
      isTrue,
    );
    expect(
      settings.chat.activeProvider.modelProfiles['deepseek-v4-pro']
          ?.supportsVision,
      isFalse,
    );
  });

  testWidgets('专业配置支持从 models.dev 按需拉取模型参数，且不覆盖用户手动修改项', (tester) async {
    setTestSurface(tester, size: const Size(1280, 2200));
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'p1',
        providers: [
          AiChatProviderProfile(
            id: 'p1',
            name: '中转站',
            baseUrl: 'https://relay.example.com/v1',
          ),
        ],
      ),
    );
    final mockCatalog = ModelsDevCatalogService(
      clientFactory: () => MockClient(
        (_) async => http.Response(
          jsonEncode({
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
                    {
                      'type': 'effort',
                      'values': ['low', 'high', 'max'],
                    },
                  ],
                  'limit': {'context': 1048576, 'output': 393216},
                },
              },
            },
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        ),
      ),
    );

    await tester.pumpWidget(
      wrapAgentWidget(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            modelsDevCatalogService: mockCatalog,
          ),
        ),
      ),
    );

    await tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();

    await enterKey(tester, 'ai-settings-chat-model', 'deepseek/deepseek-v4-pro');
    await tapKey(tester, 'ai-settings-add-model');
    await tester.pumpAndSettle();

    // 用户先手动修改上下文上限为 128K，拉取参数时必须保留该自定义值。
    await enterKey(
      tester,
      'ai-model-profile-context-input-deepseek/deepseek-v4-pro',
      '128K',
    );
    await tapKey(
      tester,
      'ai-model-profile-fetch-meta-deepseek/deepseek-v4-pro',
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(
        const Key('ai-model-profile-meta-notice-deepseek/deepseek-v4-pro'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('已保留手动修改项'), findsOneWidget);

    await tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();

    final saved = settings.chat
        .providerById('p1')!
        .modelProfiles['deepseek/deepseek-v4-pro']!;
    expect(saved.supportsVision, isFalse);
    expect(saved.supportsThinking, isTrue);
    expect(saved.reasoningEfforts, ['low', 'high', 'max']);
    expect(saved.maxOutputTokens, 393216);
    expect(saved.contextWindowTokens, 128000);
  });

  testWidgets('窄屏下协议筛选下拉独占整行不被挤压，卡片能力图标与操作栏不溢出', (tester) async {
    setTestSurface(tester, size: const Size(360, 900));
    final settings = AiSettings(
      chat: AiChatConfig(
        enabled: true,
        activeProviderId: 'deepseek',
        providers: [
          AiChatProviderProfile(
            id: 'deepseek',
            name: 'DeepSeek',
            protocol: ChatApiProtocol.openaiCompletions,
            baseUrl: 'https://api.deepseek.com',
            activeModelId: 'deepseek-flash',
            modelProfiles: const {
              'deepseek-flash': AiModelProfile(
                modelId: 'deepseek-flash',
                displayName: 'DeepSeek V4 Flash',
                supportsVision: true,
                supportsThinking: true,
                contextWindowTokens: 1048576,
              ),
            },
            capabilityCache: ModelCapabilityCache(
              baseUrl: 'https://api.deepseek.com',
              modelId: 'deepseek-flash',
              protocol: ChatApiProtocol.openaiCompletions,
              authOk: true,
              toolsOk: true,
              visionOk: true,
              testedAt: DateTime.utc(2027, 1, 1),
            ),
            lastLatencyMs: 320,
          ),
          const AiChatProviderProfile(
            id: 'backup',
            name: 'Backup',
            protocol: ChatApiProtocol.openaiCompletions,
            baseUrl: 'https://api.example.com',
            activeModelId: 'model-a',
            modelProfiles: {
              'model-a': AiModelProfile(modelId: 'model-a'),
            },
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      wrapAgentWidget(
        SingleChildScrollView(
          child: AiSettingsPanel(
            settings: settings,
            providerKeyStatuses: const {'deepseek': true, 'backup': true},
            onChanged: (_) {},
          ),
        ),
      ),
    );

    // 窄屏下协议筛选下拉独占整行，宽度充足，不再被按钮挤压。
    final filterRect = tester.getRect(
      find.byKey(const Key('ai-settings-protocol-filter')),
    );
    final quickRect = tester.getRect(
      find.byKey(const Key('ai-settings-quick-setup')),
    );
    final addRect = tester.getRect(
      find.byKey(const Key('ai-settings-add-provider')),
    );
    expect(filterRect.width, greaterThan(220));
    expect(filterRect.top, greaterThanOrEqualTo(quickRect.bottom - 1));
    expect(filterRect.top, greaterThanOrEqualTo(addRect.bottom - 1));

    // 卡片不再展示「已保存密钥」「鉴权通过」「上下文」等冗余文字标签。
    final card = find.byKey(const Key('ai-provider-card-deepseek'));
    expect(
      find.descendant(of: card, matching: find.text('已保存密钥')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('鉴权通过')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.textContaining('上下文')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('支持识图')),
      findsNothing,
    );
    expect(
      find.descendant(of: card, matching: find.text('支持工具调用')),
      findsNothing,
    );

    // 改为紧凑能力图标徽章展示（识图 / 思考 / 工具调用）。
    expect(
      find.byKey(const Key('ai-provider-cap-vision-deepseek')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-provider-cap-thinking-deepseek')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-provider-cap-tools-deepseek')),
      findsOneWidget,
    );

    // 未启用卡片使用精简文案「启用」，且两个按钮与 4 个图标都不超出卡片右边界。
    final backupCard = find.byKey(const Key('ai-provider-card-backup'));
    final backupRect = tester.getRect(backupCard);
    expect(
      find.descendant(of: backupCard, matching: find.text('启用')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: backupCard, matching: find.text('切换启用')),
      findsNothing,
    );
    for (final key in const [
      'ai-provider-activate-backup',
      'ai-provider-test-backup',
      'ai-provider-model-menu-backup',
      'ai-provider-edit-backup',
      'ai-provider-duplicate-backup',
      'ai-provider-delete-backup',
    ]) {
      final rect = tester.getRect(find.byKey(Key(key)));
      expect(rect.left, greaterThanOrEqualTo(backupRect.left), reason: key);
      expect(rect.right, lessThanOrEqualTo(backupRect.right), reason: key);
    }
    expect(tester.takeException(), isNull);
  });
}

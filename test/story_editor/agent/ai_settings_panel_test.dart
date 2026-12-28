import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show CapabilityProbeResult, DiscoveredModelInfo;
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: buildAppTheme(light: false),
    builder: (context, inner) => AkControlTheme(
      colors: AkSemantic.dark,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: child,
      ),
    ),
  );
}

void _setSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 2200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _enterInput(
  WidgetTester tester,
  String key,
  String text,
) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.enterText(
    find.descendant(of: target, matching: find.byType(EditableText)),
    text,
  );
  await tester.pump();
}

String _inputText(WidgetTester tester, String key) {
  final editable = tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(Key(key)),
      matching: find.byType(EditableText),
    ),
  );
  return editable.controller.text;
}

Future<void> _tapKey(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}

void main() {
  testWidgets('对话空态展示引导，新增弹窗支持预设、URL 预览与 Ollama 局域网风险提示',
      (tester) async {
    _setSurface(tester);
    var settings = const AiSettings();
    await tester.pumpWidget(
      _wrap(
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

    await _tapKey(tester, 'ai-settings-add-provider');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);

    // Anthropic 预设不会拼出 /v1/v1。
    await _tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic Claude').last);
    await tester.pumpAndSettle();
    expect(
      _inputText(tester, 'ai-provider-editor-name'),
      'Anthropic Claude',
    );
    expect(
      _inputText(tester, 'ai-provider-editor-url'),
      'https://api.anthropic.com',
    );
    expect(
      find.textContaining('实际请求地址：https://api.anthropic.com/v1/messages'),
      findsOneWidget,
    );
    expect(find.textContaining('/v1/v1'), findsNothing);

    // Gemini 预设展示协议实际地址。
    await _tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Google Gemini').last);
    await tester.pumpAndSettle();
    expect(
      _inputText(tester, 'ai-provider-editor-url'),
      'https://generativelanguage.googleapis.com/v1beta',
    );
    final actualUrl = tester.widget<Text>(
      find.byKey(const Key('ai-provider-editor-actual-url')),
    );
    expect(actualUrl.data, contains('generativelanguage.googleapis.com'));
    expect(actualUrl.data, isNot(contains('/v1/v1')));
    expect(actualUrl.data, contains('/v1beta/models'));

    // Ollama 预设要求本地 HTTP，自动打开开关并展示明文风险。
    await _tapKey(tester, 'ai-provider-preset-select');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ollama 本地模型').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<AkSwitch>(
        find.byKey(const Key('ai-provider-editor-allow-lan')),
      ).value,
      isTrue,
    );
    expect(
      find.byKey(const Key('ai-provider-editor-plaintext-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('明文传输'), findsWidgets);

    await _tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsNothing);
    final provider = settings.chat.effectiveProviders.single;
    expect(provider.name, 'Ollama 本地模型');
    expect(provider.protocol, ChatApiProtocol.openaiCompletions);
    expect(provider.baseUrl, 'http://127.0.0.1:11434/v1');
    expect(provider.allowLanHttp, isTrue);
    expect(settings.chat.activeProviderId, provider.id);
    expect(find.text('Ollama 本地模型'), findsOneWidget);
    expect(find.text('未保存密钥'), findsOneWidget);
    expect(find.text('使用中'), findsOneWidget);
  });

  testWidgets('生图密钥清除保持独立，供应商编辑弹窗可单独清除该供应商密钥',
      (tester) async {
    _setSurface(tester);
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
      image: AiImageConfig(enabled: true, baseUrl: 'https://img.example.com/v1'),
    );
    await tester.pumpWidget(
      _wrap(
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

    expect(find.text('已保存密钥'), findsWidgets);
    expect(find.text('图片密钥已保存'), findsOneWidget);
    await _tapKey(tester, 'ai-settings-clear-image-key');
    expect(imageCleared, 1);
    expect(find.text('已保存密钥'), findsWidgets);

    await _tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();
    expect(find.text('已保存密钥'), findsWidgets);
    await _tapKey(tester, 'ai-provider-editor-clear-key');
    expect(find.text('密钥将在保存后清除'), findsOneWidget);
    await _tapKey(tester, 'ai-provider-editor-save');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p1')),
        matching: find.text('未保存密钥'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('供应商卡片展示能力缓存标签与协议匹配校验', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(
            chat: AiChatConfig(
              enabled: true,
              activeProviderId: 'p1',
              providers: [
                AiChatProviderProfile(
                  id: 'p1',
                  name: '测试网关',
                  baseUrl: 'https://api.example.com/v1',
                  activeModelId: 'gpt-4o-mini',
                  capabilityCache: ModelCapabilityCache(
                    protocol: ChatApiProtocol.openaiCompletions,
                    baseUrl: 'https://api.example.com/v1',
                    modelId: 'gpt-4o-mini',
                    authOk: true,
                    toolsOk: true,
                    visionOk: false,
                  ),
                ),
              ],
            ),
          ),
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.text('鉴权通过'), findsOneWidget);
    expect(find.text('支持工具调用'), findsOneWidget);
    expect(find.text('不支持识图'), findsOneWidget);
  });

  testWidgets('多供应商卡片支持协议筛选、一键热切换、模型快切、复制与删除确认',
      (tester) async {
    _setSurface(tester);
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
      _wrap(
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
    await _tapKey(tester, 'ai-settings-protocol-filter');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic（1）').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-provider-card-p1')), findsNothing);
    expect(find.byKey(const Key('ai-provider-card-p2')), findsOneWidget);
    await _tapKey(tester, 'ai-settings-protocol-filter');
    await tester.pumpAndSettle();
    await tester.tap(find.text('全部（2）').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-provider-card-p1')), findsOneWidget);

    // 一键热切换激活供应商。
    await _tapKey(tester, 'ai-provider-activate-p2');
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
    await _tapKey(tester, 'ai-provider-model-menu-p2');
    await tester.pumpAndSettle();
    await tester.tap(find.text('claude-haiku').last);
    await tester.pumpAndSettle();
    expect(
      settings.chat.providerById('p2')?.activeModelId,
      'claude-haiku',
    );

    // 复制生成唯一 ID 且不携带能力缓存与密钥。
    await _tapKey(tester, 'ai-provider-duplicate-p1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNotNull);
    expect(settings.chat.providerById('p1_copy_1')?.name, 'OpenAI 主线路 副本');
    await _tapKey(tester, 'ai-provider-duplicate-p1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_2'), isNotNull);

    // 删除需要二次确认。
    await _tapKey(tester, 'ai-provider-delete-p1_copy_1');
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.textContaining('确定删除供应商'), findsOneWidget);
    await _tapKey(tester, 'ai-provider-delete-cancel-p1_copy_1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNotNull);

    await _tapKey(tester, 'ai-provider-delete-p1_copy_1');
    await tester.pumpAndSettle();
    await _tapKey(tester, 'ai-provider-delete-confirm-p1_copy_1');
    await tester.pumpAndSettle();
    expect(settings.chat.providerById('p1_copy_1'), isNull);
  });

  testWidgets('高级兼容参数支持编辑并持久化回 settings', (tester) async {
    _setSurface(tester);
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
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    await _tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();

    // 兼容区默认收起。
    expect(find.byKey(const Key('ai-provider-editor-auth-header')), findsNothing);
    final accordion = find.byKey(const Key('ai-provider-editor-compat'));
    await tester.ensureVisible(accordion);
    await tester.tap(find.text('高级兼容参数'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-provider-editor-auth-header')), findsOneWidget);

    await _tapKey(tester, 'ai-provider-editor-auth-header');
    await tester.pumpAndSettle();
    await tester.tap(find.text('x-api-key').last);
    await tester.pumpAndSettle();

    await _tapKey(tester, 'ai-provider-editor-thinking-wire');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Anthropic adaptive effort').last);
    await tester.pumpAndSettle();

    await _tapKey(tester, 'ai-provider-editor-strip-beta');
    await _enterInput(
      tester,
      'ai-provider-editor-custom-headers',
      'Authorization: Bearer hidden-token\nHost: evil.example.com',
    );
    expect(
      find.byKey(const Key('ai-provider-editor-header-risk-warning')),
      findsOneWidget,
    );

    await _tapKey(tester, 'ai-provider-editor-save');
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
    _setSurface(tester);
    var settings = const AiSettings(chat: AiChatConfig(enabled: true));
    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onTestChatProvider: (provider, {apiKey, saveOnPass = false}) async =>
                CapabilityProbeResult(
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

    await _tapKey(tester, 'ai-settings-add-provider');
    await tester.pumpAndSettle();
    await _enterInput(tester, 'ai-provider-editor-name', '失败网关');
    await _enterInput(tester, 'ai-provider-editor-url', 'https://api.example.com/v1');
    await _enterInput(tester, 'ai-provider-editor-api-key', 'sk-secret-should-hide');
    await _tapKey(tester, 'ai-provider-editor-test-and-save');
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
    _setSurface(tester);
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
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onTestChatProvider: (provider, {apiKey, saveOnPass = false}) async {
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

    await _tapKey(tester, 'ai-provider-test-p2');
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
    expect(
      find.descendant(
        of: find.byKey(const Key('ai-provider-card-p2')),
        matching: find.text('鉴权通过'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('生成测试图必须先弹出二次确认弹窗，确认后才触发回调', (tester) async {
    _setSurface(tester);
    var generated = 0;
    await tester.pumpWidget(
      _wrap(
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
    await _tapKey(tester, 'ai-settings-generate-test-image');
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

    await _tapKey(tester, 'ai-settings-generate-test-cancel');
    await tester.pumpAndSettle();
    expect(generated, 0);

    await _tapKey(tester, 'ai-settings-generate-test-image');
    await tester.pumpAndSettle();
    await _tapKey(tester, 'ai-settings-generate-test-confirm');
    await tester.pumpAndSettle();
    expect(generated, 1);
  });

  testWidgets('不再展示隐私与图片外发配置区块', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(),
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.text('隐私与图片外发'), findsNothing);
    expect(find.byKey(const Key('ai-settings-allow-image-egress')), findsNothing);
    expect(find.byKey(const Key('ai-settings-ack-first-send')), findsNothing);
  });

  testWidgets('编辑供应商获取模型并导入：保留已有配置且自动预填上下文上限',
      (tester) async {
    _setSurface(tester);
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
      _wrap(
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

    await _tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();
    await _tapKey(tester, 'ai-settings-fetch-models');
    await tester.pumpAndSettle();
    expect(fetchCalls, 1);
    expect(find.byType(AkDialog), findsWidgets);
    expect(find.text('已添加'), findsOneWidget);

    await _enterInput(tester, 'ai-model-picker-search', 'reasoner');
    expect(find.text('vision-reasoner'), findsOneWidget);
    expect(find.text('text-fast'), findsNothing);

    await _tapKey(tester, 'ai-model-picker-item-vision-reasoner');
    await _tapKey(tester, 'ai-model-picker-import-and-use');
    await tester.pumpAndSettle();
    await _tapKey(tester, 'ai-provider-editor-save');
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

  testWidgets('编辑弹窗支持手填模型、思考强度/预算、最大输出与上下文上限',
      (tester) async {
    _setSurface(tester);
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
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
          ),
        ),
      ),
    );

    await _tapKey(tester, 'ai-provider-edit-p1');
    await tester.pumpAndSettle();

    await _enterInput(tester, 'ai-settings-chat-model', 'my-custom-model');
    await _tapKey(tester, 'ai-settings-add-model');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('ai-model-profile-my-custom-model')), findsOneWidget);
    expect(
      find.byKey(const Key('ai-model-profile-context-badge-my-custom-model')),
      findsOneWidget,
    );
    expect(find.text('上下文 默认 256K'), findsOneWidget);

    await _tapKey(tester, 'ai-model-profile-vision-my-custom-model');
    await _tapKey(tester, 'ai-model-profile-thinking-my-custom-model');
    expect(
      find.byKey(const Key('ai-model-profile-effort-my-custom-model')),
      findsOneWidget,
    );

    // 逐个录入时会去除首尾空白。
    await _enterInput(
      tester,
      'ai-model-profile-efforts-input-my-custom-model',
      ' high ',
    );
    await _tapKey(tester, 'ai-model-profile-efforts-add-my-custom-model');
    // 逗号批量录入并保序去重。
    await _enterInput(
      tester,
      'ai-model-profile-efforts-input-my-custom-model',
      'low, high，medium',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    await _tapKey(tester, 'ai-model-profile-effort-my-custom-model');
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

    // 思考预算直接输入（无多按钮预设）。
    await _enterInput(
      tester,
      'ai-model-profile-thinking-budget-input-my-custom-model',
      '8192',
    );
    await _tapKey(
      tester,
      'ai-model-profile-thinking-budget-apply-my-custom-model',
    );
    await _enterInput(
      tester,
      'ai-model-profile-max-output-input-my-custom-model',
      '2048',
    );
    await _tapKey(tester, 'ai-model-profile-max-output-apply-my-custom-model');

    // 上下文直接输入（无多按钮预设）。
    expect(
      find.byKey(const Key('ai-model-profile-context-128K-my-custom-model')),
      findsNothing,
    );
    await _enterInput(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      '150000',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-my-custom-model');
    expect(find.text('上下文 150K'), findsOneWidget);
    await _enterInput(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      'abc',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-my-custom-model');
    expect(find.textContaining('无效的上下文上限'), findsOneWidget);
    await _enterInput(
      tester,
      'ai-model-profile-context-input-my-custom-model',
      '128K',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-my-custom-model');
    expect(find.text('上下文 128K'), findsOneWidget);

    await _tapKey(tester, 'ai-provider-editor-save');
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
    _setSurface(tester);
    var settings = const AiSettings(
      image: AiImageConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
        modelId: 'gpt-image-1',
        status: ImageServiceStatus.configured,
      ),
    );

    await tester.pumpWidget(
      _wrap(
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
    await _tapKey(tester, 'ai-settings-image-url-help');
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

    await _tapKey(tester, 'ai-settings-image-supports-edits');
    expect(settings.image.supportsEdits, isFalse);
    await _tapKey(tester, 'ai-settings-image-transparent-background');
    expect(settings.image.supportsTransparentBackground, isTrue);

    await _tapKey(tester, 'ai-settings-image-response-format');
    await tester.pumpAndSettle();
    await tester.tap(find.text('不发送').last);
    await tester.pumpAndSettle();
    expect(settings.image.sendResponseFormat, isFalse);
  });

  testWidgets('Android（isDesktop: false）隐藏 MCP 区块', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(),
          onChanged: (_) {},
          isDesktop: false,
          mcpStatus: McpPanelStatus.enabled,
          mcpConfig: const McpConfigView(
            executablePath: '/data/local/mcp-server',
            stdioConfigJson: '{"mcpServers":{}}',
          ),
          mcpClients: const [McpClientView(id: 'c1', name: 'Claude Desktop')],
          mcpSessions: [
            const McpSessionView(
              id: 's1',
              clientName: 'Claude Desktop',
              permissionLevel: SessionPermissionLevel.readWrite,
              scopeLabel: '场景 1',
            ),
          ],
        ),
      ),
    );
    expect(find.text('外部 Agent（MCP）'), findsNothing);
    expect(find.byKey(const Key('ai-settings-mcp-enabled')), findsNothing);
    expect(find.textContaining('/data/local/mcp-server'), findsNothing);
    expect(find.text('Claude Desktop'), findsNothing);
  });

  testWidgets('桌面端（isDesktop: true）展示 MCP 配置、状态与撤销/接管操作', (tester) async {
    _setSurface(tester);
    var copied = '';
    var refreshed = 0;
    var enabledChanged = false;
    String? takeoverId;
    String? revokedId;
    String? imageReturnSession;
    bool? imageReturnValue;

    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(
            mcp: McpServerConfig(enabled: true, allowImageReturn: true),
          ),
          onChanged: (_) {},
          isDesktop: true,
          mcpStatus: McpPanelStatus.clientConnected,
          mcpConfig: const McpConfigView(
            executablePath: r'C:\Program Files\ArkArchive\ark_mcp.exe',
            stdioConfigJson:
                '{"mcpServers":{"arkarchive":{"command":"ark_mcp.exe","args":["--stdio"]}}}',
            pairingTokenLabel: 'tok-***-123',
          ),
          mcpClients: const [
            McpClientView(
              id: 'c1',
              name: 'Claude Desktop',
              connectedAtLabel: '10:21',
            ),
          ],
          mcpSessions: const [
            McpSessionView(
              id: 's1',
              clientName: 'Claude Desktop',
              permissionLevel: SessionPermissionLevel.readOnly,
              scopeLabel: '场景 1 / 只读',
              importDirCount: 2,
              allowImageReturn: false,
            ),
            McpSessionView(
              id: 's2',
              clientName: 'Cursor',
              permissionLevel: SessionPermissionLevel.readWrite,
              scopeLabel: '整部作品',
              importDirCount: 1,
              allowImageReturn: true,
            ),
          ],
          onMcpEnabledChanged: (v) => enabledChanged = !v,
          onCopyMcpConfig: (json) => copied = json,
          onRefreshPairingToken: () => refreshed++,
          onStopAndTakeOverSession: (id) => takeoverId = id,
          onRevokeSession: (id) => revokedId = id,
          onMcpSessionImageReturnChanged: (id, value) {
            imageReturnSession = id;
            imageReturnValue = value;
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('外部 Agent（MCP）'), findsOneWidget);
    expect(find.byKey(const Key('ai-settings-mcp-status')), findsOneWidget);
    expect(find.text('客户端已连接'), findsOneWidget);
    // 配置详情默认收起，展开后显示路径、JSON 与配对令牌。
    expect(find.byKey(const Key('ai-settings-mcp-config-json')), findsNothing);
    await tester.ensureVisible(find.text('连接配置详情'));
    await tester.tap(find.text('连接配置详情'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(r'C:\Program Files\ArkArchive\ark_mcp.exe'),
      findsOneWidget,
    );
    expect(
      find.textContaining('"mcpServers"'),
      findsOneWidget,
    );
    expect(find.textContaining('配对令牌：tok-***-123'), findsOneWidget);
    expect(find.textContaining('Claude Desktop'), findsWidgets);
    expect(find.textContaining('10:21'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('可写'), findsOneWidget);
    expect(find.text('导入目录数：2'), findsOneWidget);
    expect(find.text('导入目录数：1'), findsOneWidget);

    await _tapKey(tester, 'ai-settings-mcp-copy-config');
    expect(copied, contains('"mcpServers"'));
    await _tapKey(tester, 'ai-settings-mcp-refresh-token');
    expect(refreshed, 1);
    await _tapKey(tester, 'ai-settings-mcp-enabled');
    expect(enabledChanged, isTrue);
    await _tapKey(tester, 'mcp-session-image-return-s1');
    expect(imageReturnSession, 's1');
    expect(imageReturnValue, isTrue);
    await _tapKey(tester, 'mcp-session-takeover-s1');
    expect(takeoverId, 's1');
    await _tapKey(tester, 'mcp-session-revoke-s2');
    expect(revokedId, 's2');
  });

  testWidgets('生图区块获取模型打开可搜索单选弹窗并回填模型 ID，切换地址时清空缓存', (tester) async {
    _setSurface(tester);
    var settings = const AiSettings(
      image: AiImageConfig(
        enabled: true,
        baseUrl: 'https://img.example.com/v1',
        modelId: 'old-img-model',
      ),
    );
    var fetchCalls = 0;
    String? passedKey;

    await tester.pumpWidget(
      _wrap(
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
    expect(find.byKey(const Key('ai-settings-image-model-select')), findsNothing);
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsNothing,
    );

    await _enterInput(tester, 'ai-settings-image-api-key', 'sk-img-key');
    await _tapKey(tester, 'ai-settings-fetch-image-models');
    await tester.pumpAndSettle();

    expect(fetchCalls, 1);
    expect(passedKey, 'sk-img-key');
    final dialog = find.byType(AkDialog);
    expect(dialog, findsOneWidget);
    // 展示服务返回的全部模型（含非典型命名）。
    expect(find.descendant(of: dialog, matching: find.text('gpt-4o')), findsOneWidget);
    expect(
      find.descendant(of: dialog, matching: find.text('flux-pro-1.1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('old-img-model')),
      findsOneWidget,
    );
    expect(find.descendant(of: dialog, matching: find.text('当前')), findsOneWidget);

    await _enterInput(tester, 'ai-image-model-picker-search', 'flux');
    expect(
      find.descendant(of: dialog, matching: find.text('flux-pro-1.1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.text('gpt-4o')),
      findsNothing,
    );

    await _tapKey(tester, 'ai-image-model-picker-item-flux-pro-1.1');
    await _tapKey(tester, 'ai-image-model-picker-confirm');
    await tester.pumpAndSettle();

    expect(settings.image.modelId, 'flux-pro-1.1');
    expect(
      find.byKey(const Key('ai-settings-open-image-model-picker')),
      findsOneWidget,
    );
    expect(find.text('从列表选择（3）'), findsOneWidget);

    // 切换生图服务地址后，清空旧服务的候选列表。
    await _enterInput(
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
}

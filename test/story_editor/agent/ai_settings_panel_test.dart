import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show DiscoveredModelInfo;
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

Future<void> _tapKey(WidgetTester tester, String key) async {
  final target = find.byKey(Key(key));
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target);
  await tester.pump();
}

void main() {
  testWidgets('对话 URL 实时校验，开启局域网 HTTP 时展示实际请求地址与明文风险提示',
      (tester) async {
    _setSurface(tester);
    AiSettings? changed;
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(),
          onChanged: (s) => changed = s,
        ),
      ),
    );

    await _enterInput(
      tester,
      'ai-settings-chat-url',
      'http://192.168.1.10:1234/v1',
    );
    expect(find.textContaining('服务地址必须使用 HTTPS'), findsOneWidget);
    expect(find.byKey(const Key('ai-settings-chat-plaintext-warning')), findsNothing);

    await _tapKey(tester, 'ai-settings-chat-allow-lan');
    expect(changed?.chat.allowLanHttp, isTrue);
    expect(find.byKey(const Key('ai-settings-chat-actual-url')), findsOneWidget);
    expect(
      find.textContaining('实际请求地址：http://192.168.1.10:1234/v1'),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('ai-settings-chat-plaintext-warning')),
      findsOneWidget,
    );
    expect(find.textContaining('明文传输'), findsWidgets);

    // 生图 URL 独立校验并提示明文风险。
    await _enterInput(
      tester,
      'ai-settings-image-url',
      'http://10.0.0.8:9000/v1',
    );
    await _tapKey(tester, 'ai-settings-image-allow-lan');
    expect(find.byKey(const Key('ai-settings-image-actual-url')), findsOneWidget);
    expect(
      find.byKey(const Key('ai-settings-image-plaintext-warning')),
      findsOneWidget,
    );
  });

  testWidgets('对话与生图的密钥清除按钮互相独立', (tester) async {
    _setSurface(tester);
    var chatCleared = 0;
    var imageCleared = 0;
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(),
          onChanged: (_) {},
          chatApiKeyConfigured: true,
          imageApiKeyConfigured: true,
          onClearChatApiKey: () => chatCleared++,
          onClearImageApiKey: () => imageCleared++,
        ),
      ),
    );

    expect(find.text('对话密钥已保存'), findsOneWidget);
    expect(find.text('图片密钥已保存'), findsOneWidget);

    await _tapKey(tester, 'ai-settings-clear-chat-key');
    expect(chatCleared, 1);
    expect(imageCleared, 0);

    await _tapKey(tester, 'ai-settings-clear-image-key');
    expect(chatCleared, 1);
    expect(imageCleared, 1);
  });

  testWidgets('对话能力缓存展示鉴权/工具/识图状态标签', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(
            chat: AiChatConfig(
              enabled: true,
              baseUrl: 'https://api.example.com/v1',
              modelId: 'gpt-4o-mini',
              capabilityCache: ModelCapabilityCache(
                baseUrl: 'https://api.example.com/v1',
                modelId: 'gpt-4o-mini',
                authOk: true,
                toolsOk: true,
                visionOk: false,
              ),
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

  testWidgets('获取模型打开可搜索弹窗并导入保留已有配置', (tester) async {
    _setSurface(tester);
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
        modelId: 'existing-model',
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
    );
    var fetchCalls = 0;

    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AiSettingsPanel(
            settings: settings,
            onChanged: (next) => setState(() => settings = next),
            onFetchChatModels: (_, {chatApiKey}) async {
              fetchCalls++;
              return const [
                DiscoveredModelInfo(
                  id: 'existing-model',
                  supportsVision: true,
                  supportsThinking: false,
                ),
                DiscoveredModelInfo(
                  id: 'vision-reasoner',
                  displayName: 'Vision Reasoner',
                  supportsVision: true,
                  supportsThinking: true,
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

    await _tapKey(tester, 'ai-settings-fetch-models');
    await tester.pumpAndSettle();
    expect(fetchCalls, 1);
    expect(find.byType(AkDialog), findsOneWidget);
    expect(find.text('已添加'), findsOneWidget);

    await _enterInput(tester, 'ai-model-picker-search', 'reasoner');
    expect(find.text('vision-reasoner'), findsOneWidget);
    expect(find.text('text-fast'), findsNothing);

    await _tapKey(tester, 'ai-model-picker-item-vision-reasoner');
    await _tapKey(tester, 'ai-model-picker-import-and-use');
    await tester.pumpAndSettle();

    expect(settings.chat.modelId, 'vision-reasoner');
    // 原有模型配置保留不被覆盖。
    final kept = settings.chat.profileFor('existing-model')!;
    expect(kept.supportsVision, isFalse);
    expect(kept.supportsThinking, isTrue);
    expect(kept.reasoningEfforts, ['high']);
    expect(kept.reasoningEffort, 'high');
    // 新导入模型继承元数据能力。
    final added = settings.chat.profileFor('vision-reasoner')!;
    expect(added.displayName, 'Vision Reasoner');
    expect(added.supportsVision, isTrue);
    expect(added.supportsThinking, isTrue);
  });

  testWidgets('支持手填添加模型并配置自定义思考强度', (tester) async {
    _setSurface(tester);
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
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

    await _enterInput(tester, 'ai-settings-chat-model', 'my-custom-model');
    await _tapKey(tester, 'ai-settings-add-model');
    await tester.pumpAndSettle();

    expect(settings.chat.profileFor('my-custom-model')?.supportsVision, isTrue);
    expect(
      settings.chat.profileFor('my-custom-model')?.supportsThinking,
      isFalse,
    );

    await _tapKey(tester, 'ai-model-profile-vision-my-custom-model');
    expect(
      settings.chat.profileFor('my-custom-model')?.supportsVision,
      isFalse,
    );

    await _tapKey(tester, 'ai-model-profile-thinking-my-custom-model');
    expect(
      settings.chat.profileFor('my-custom-model')?.supportsThinking,
      isTrue,
    );
    expect(
      find.byKey(const Key('ai-model-profile-thinking-mode-my-custom-model')),
      findsNothing,
    );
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
    expect(
      settings.chat.profileFor('my-custom-model')?.reasoningEfforts,
      ['high'],
    );

    // 逗号批量录入并保序去重。
    await _enterInput(
      tester,
      'ai-model-profile-efforts-input-my-custom-model',
      'low, high，medium',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(
      settings.chat.profileFor('my-custom-model')?.reasoningEfforts,
      ['high', 'low', 'medium'],
    );

    // 选择当前默认思考强度。
    await _tapKey(tester, 'ai-model-profile-effort-my-custom-model');
    await tester.pumpAndSettle();
    await tester.tap(find.text('high').last);
    await tester.pumpAndSettle();
    expect(
      settings.chat.profileFor('my-custom-model')?.reasoningEffort,
      'high',
    );

    // 删除已选中的芯片时自动回退到自动（不传）。
    final chip = find.byKey(
      const Key('ai-model-profile-effort-chip-my-custom-model-high'),
    );
    await tester.ensureVisible(chip);
    await tester.tap(
      find.descendant(of: chip, matching: find.byIcon(Icons.close)),
    );
    await tester.pump();
    final afterDelete = settings.chat.profileFor('my-custom-model')!;
    expect(afterDelete.reasoningEfforts, ['low', 'medium']);
    expect(afterDelete.reasoningEffort, '');

    await _tapKey(tester, 'ai-model-profile-remove-my-custom-model');
    expect(settings.chat.profileFor('my-custom-model'), isNull);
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
    expect(
      find.text('文生图：https://api.example.com/v1/images/generations'),
      findsOneWidget,
    );
    expect(
      find.text('参考图编辑：https://api.example.com/v1/images/edits'),
      findsOneWidget,
    );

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

  testWidgets('模型上下文上限支持默认、预设与自定义输入', (tester) async {
    _setSurface(tester);
    var settings = const AiSettings(
      chat: AiChatConfig(
        enabled: true,
        baseUrl: 'https://api.example.com/v1',
        modelId: 'context-model',
        modelProfiles: {
          'context-model': AiModelProfile(modelId: 'context-model'),
        },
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
    await tester.pump();

    expect(find.text('上下文 默认 256K'), findsOneWidget);
    expect(
      find.textContaining('留空默认 256K，达到上限 85% 时'),
      findsOneWidget,
    );

    await _tapKey(tester, 'ai-model-profile-context-128K-context-model');
    expect(
      settings.chat.profileFor('context-model')?.contextWindowTokens,
      128000,
    );
    expect(find.text('上下文 128K'), findsOneWidget);

    await _enterInput(
      tester,
      'ai-model-profile-context-input-context-model',
      '200k',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-context-model');
    expect(
      settings.chat.profileFor('context-model')?.contextWindowTokens,
      200000,
    );
    expect(find.text('上下文 200K'), findsOneWidget);

    await _enterInput(
      tester,
      'ai-model-profile-context-input-context-model',
      '150000',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-context-model');
    expect(
      settings.chat.profileFor('context-model')?.contextWindowTokens,
      150000,
    );

    // 非法输入不写入配置。
    await _enterInput(
      tester,
      'ai-model-profile-context-input-context-model',
      'abc',
    );
    await _tapKey(tester, 'ai-model-profile-context-apply-context-model');
    expect(
      settings.chat.profileFor('context-model')?.contextWindowTokens,
      150000,
    );
    expect(find.textContaining('无效的上下文上限'), findsOneWidget);

    await _tapKey(tester, 'ai-model-profile-context-default-context-model');
    expect(
      settings.chat.profileFor('context-model')?.contextWindowTokens,
      isNull,
    );
    expect(find.text('上下文 默认 256K'), findsOneWidget);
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

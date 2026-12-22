import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings_panel.dart';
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

  testWidgets('禁止图片外发时展示禁用视觉回传与 /images/edits 的说明', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AiSettingsPanel(
          settings: const AiSettings(
            privacy: AiPrivacyConfig(allowImageEgress: false),
          ),
          onChanged: (_) {},
        ),
      ),
    );
    expect(
      find.textContaining('禁用视觉回传和 /images/edits，仅允许纯文生图'),
      findsOneWidget,
    );
    await _tapKey(tester, 'ai-settings-allow-image-egress');
    expect(
      find.byKey(const Key('ai-settings-egress-disabled-note')),
      findsNothing,
    );
    expect(find.textContaining('首次外发图片去向'), findsOneWidget);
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
}

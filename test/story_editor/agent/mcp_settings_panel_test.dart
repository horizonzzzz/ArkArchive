import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_editor_widgets.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_settings_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

void main() {
  group('McpSettingsPanel', () {
    testWidgets('未启用状态展示开关与折叠端口校验，非法端口不回调', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2400));
      bool? enabled;
      int? port;
      var copyEndpoint = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(),
            runtimeState: McpServerRuntimeState.stopped,
            endpointUrl: 'http://127.0.0.1:38471/mcp',
            projects: const [],
            activeSessions: const [],
            onEnabledChanged: (value) => enabled = value,
            onPortChanged: (value) => port = value,
            onCopyEndpoint: () => copyEndpoint++,
          ),
        ),
      );

      expect(find.text('未启用'), findsOneWidget);
      expect(find.text('连接配置与令牌'), findsNothing);
      expect(find.text('Bearer Token'), findsNothing);
      // 未启用时不展示地址与客户端配置，也不含令牌相关操作。
      expect(find.text('http://127.0.0.1:38471/mcp'), findsNothing);
      expect(find.byKey(const Key('mcp-copy-endpoint')), findsNothing);
      expect(find.byKey(const Key('mcp-token-rotate')), findsNothing);
      expect(find.text('重置令牌'), findsNothing);
      expect(find.text('复制客户端配置'), findsNothing);

      await tapKey(tester, 'mcp-enabled-switch');
      expect(enabled, isTrue);

      // 高级设置默认折叠。
      expect(find.byKey(const Key('mcp-port-input')), findsNothing);
      expect(find.byKey(const Key('mcp-port-save')), findsNothing);
      await tapKey(tester, 'mcp-advanced-toggle');
      expect(find.byKey(const Key('mcp-port-input')), findsOneWidget);

      // 非法端口：1023 与 65536 都拒绝。
      for (final bad in ['1023', '65536', 'abc', '-1']) {
        await enterKey(tester, 'mcp-port-input', bad);
        await tapKey(tester, 'mcp-port-save');
        expect(find.text('端口需为 1024-65535，或填 0 自动选择'), findsOneWidget);
        expect(port, isNull, reason: bad);
      }

      await enterKey(tester, 'mcp-port-input', '0');
      await tapKey(tester, 'mcp-port-save');
      expect(port, 0);
      expect(find.text('端口需为 1024-65535，或填 0 自动选择'), findsNothing);

      await enterKey(tester, 'mcp-port-input', '45000');
      await tapKey(tester, 'mcp-port-save');
      expect(port, 45000);
      expect(copyEndpoint, 0);

      // 外部配置变化后端口输入框与折叠按钮文案同步。
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(port: 52000),
            runtimeState: McpServerRuntimeState.stopped,
            projects: const [],
            activeSessions: const [],
            onPortChanged: (value) => port = value,
          ),
        ),
      );
      expect(inputText(tester, 'mcp-port-input'), '52000');
      expect(find.text('高级设置（端口 52000）'), findsOneWidget);
    });

    testWidgets('运行中展示地址、异常信息与客户端配置复制', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      var copyConfigCalls = 0;
      var copyEndpointCalls = 0;
      const endpoint = 'http://127.0.0.1:38471/mcp';
      const clientJson =
          '{"mcpServers":{"ark-archive":{"url":"http://127.0.0.1:38471/mcp"}}}';
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.running,
            endpointUrl: endpoint,
            clientConfigJson: clientJson,
            projects: const [],
            activeSessions: const [],
            onCopyConfig: () => copyConfigCalls = (copyConfigCalls) + 1,
            onCopyEndpoint: () => copyEndpointCalls++,
          ),
        ),
      );

      expect(find.text('运行中'), findsOneWidget);
      expect(find.text(endpoint), findsOneWidget);
      expect(find.text(clientJson), findsOneWidget);
      expect(find.text('Bearer Token'), findsNothing);
      expect(find.textContaining('Authorization'), findsNothing);

      await tapKey(tester, 'mcp-copy-endpoint');
      expect(copyEndpointCalls, 1);
      await tapKey(tester, 'mcp-copy-client-config');
      expect(copyConfigCalls, 1);

      // 异常状态展示脱敏错误信息。
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.error,
            endpointUrl: endpoint,
            runtimeError: '端口 38471 已被占用',
            projects: const [],
            activeSessions: const [],
          ),
        ),
      );
      expect(find.text('异常'), findsOneWidget);
      expect(find.text('端口 38471 已被占用'), findsOneWidget);
    });

    testWidgets('作品授权单行开关、无只读可写切换且空态提示', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      final authorizes = <String>[];
      final revokes = <String>[];
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true)
                .withProjectGrant('p1')
                .withProjectGrant('p2'),
            runtimeState: McpServerRuntimeState.stopped,
            projects: const [
              McpProjectEntryView(
                projectId: 'p1',
                title: '泰拉编年史',
                isOpenInEditor: true,
                isAuthorized: true,
                hasActiveWriterSession: true,
              ),
              McpProjectEntryView(
                projectId: 'p2',
                title: '罗德岛日志',
                isAuthorized: true,
              ),
              McpProjectEntryView(projectId: 'p3', title: '未授权作品'),
            ],
            activeSessions: const [],
            onAuthorizeProject: authorizes.add,
            onRevokeProject: revokes.add,
          ),
        ),
      );

      expect(find.text('泰拉编年史'), findsOneWidget);
      expect(find.text('当前打开'), findsOneWidget);
      expect(find.text('外部编辑中'), findsOneWidget);
      expect(find.text('罗德岛日志'), findsOneWidget);

      // 不再提供「可写 / 只读」二级权限按钮行。
      expect(find.text('权限'), findsNothing);
      expect(find.text('可写'), findsNothing);
      expect(find.text('只读'), findsNothing);
      expect(find.byKey(const Key('mcp-project-writable-p1')), findsNothing);
      expect(find.byKey(const Key('mcp-project-readonly-p1')), findsNothing);

      await tapKey(tester, 'mcp-project-auth-p3', settle: false);
      await tester.pump();
      expect(authorizes, ['p3']);

      await tapKey(tester, 'mcp-project-auth-p1', settle: false);
      await tester.pump();
      expect(revokes, ['p1']);
    });

    testWidgets('无作品时展示空态；目录白名单可添加与移除；无行为开关', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      final removed = <String>[];
      var added = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(
              allowedImportDirs: ['/tmp/assets', '/data/music'],
            ),
            runtimeState: McpServerRuntimeState.running,
            projects: const [],
            activeSessions: const [],
            onAddImportDir: () => added++,
            onRemoveImportDir: removed.add,
          ),
        ),
      );

      expect(find.text('暂无本地作品'), findsOneWidget);
      expect(find.text('/tmp/assets'), findsOneWidget);
      expect(find.text('/data/music'), findsOneWidget);

      // 已移除协作行为开关。
      expect(find.text('允许返回试播画面与素材拼图'), findsNothing);
      expect(find.text('编辑器跟随高亮定位'), findsNothing);
      expect(find.byKey(const Key('mcp-follow-focus-switch')), findsNothing);
      expect(
        find.byKey(const Key('mcp-allow-image-return-switch')),
        findsNothing,
      );

      await tapKey(tester, 'mcp-remove-import-dir-1');
      expect(removed, ['/data/music']);
      await tapKey(tester, 'mcp-add-import-dir');
      expect(added, 1);
    });

    testWidgets('活跃外部会话逐条展示并支持停止接管与断开', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      final actions = <String>[];
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.running,
            projects: const [],
            activeSessions: const [
              McpActiveSessionView(
                sessionId: 's1',
                clientName: 'Claude Code',
                boundProjectId: 'p1',
                boundProjectTitle: '泰拉编年史',
                canWrite: true,
                writeCount: 3,
                isEditing: true,
                editReason: '更新第二幕对白',
              ),
              McpActiveSessionView(
                sessionId: 's2',
                clientName: 'Cursor',
                boundProjectId: 'p2',
                boundProjectTitle: '罗德岛日志',
                canWrite: true,
                isEditing: false,
              ),
            ],
            onStopAndTakeOverSession: (id) => actions.add('takeover:$id'),
            onRevokeSession: (id) => actions.add('revoke:$id'),
          ),
        ),
      );

      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Cursor'), findsOneWidget);
      expect(find.text('编辑中'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('绑定作品：泰拉编年史'), findsOneWidget);
      expect(find.text('编辑说明：更新第二幕对白'), findsOneWidget);
      expect(find.text('已写 3 次'), findsOneWidget);
      expect(find.text('绑定作品：罗德岛日志'), findsOneWidget);
      expect(find.text('已写 0 次'), findsOneWidget);
      expect(
        find.byKey(const Key('mcp-session-takeover-s2')),
        findsNothing,
      );

      await tapKey(tester, 'mcp-session-takeover-s1');
      expect(actions, ['takeover:s1']);
      await tapKey(tester, 'mcp-session-revoke-s2');
      expect(actions, ['takeover:s1', 'revoke:s2']);

      // 无会话时展示空提示。
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.running,
            projects: const [],
            activeSessions: const [],
          ),
        ),
      );
      expect(find.text('当前没有外部客户端会话。'), findsOneWidget);
    });

    testWidgets('说明文案收进 AkHelpTip，默认不直显且点击图标展开、点外部收起', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2400));
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.running,
            endpointUrl: 'http://127.0.0.1:38471/mcp',
            clientConfigJson: '{"mcpServers":{}}',
            projects: const [],
            activeSessions: const [],
          ),
        ),
      );

      final hiddenTexts = [
        '允许外部 AI 客户端通过本机 Streamable HTTP 访问当前作品。',
        '仅在应用运行期间监听本机回环地址。',
        '适用于支持 Streamable HTTP 的外部 AI 客户端。',
        '开启后外部 MCP 客户端可读取此作品，并在开启编辑回合后修改内容。',
        '外部客户端只能从下列目录导入图片或音频素材。',
        '当前已连接的外部客户端会话；仅在开启编辑回合后显示为编辑中。停止并接管仅打断当次编辑，不取消作品授权；如需彻底切断请点断开。',
      ];
      for (final text in hiddenTexts) {
        expect(find.text(text), findsNothing);
      }

      // 逐个验证各区块与开关旁的感叹号图标均可展开对应说明。
      final pairs = [
        ('mcp-service-help', hiddenTexts[0]),
        ('mcp-enabled-help', hiddenTexts[1]),
        ('mcp-client-config-help', hiddenTexts[2]),
        ('mcp-projects-help', hiddenTexts[3]),
        ('mcp-import-dirs-help', hiddenTexts[4]),
        ('mcp-sessions-help', hiddenTexts[5]),
      ];
      for (final (key, message) in pairs) {
        await tapKey(tester, key);
        expect(find.text(message), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.text(message), findsNothing);
      }

      await tapKey(tester, 'mcp-advanced-toggle');
      expect(find.text('端口需为 1024-65535，或填 0 自动选择。'), findsNothing);
      await tapKey(tester, 'mcp-port-help');
      expect(find.text('端口需为 1024-65535，或填 0 自动选择。'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('端口需为 1024-65535，或填 0 自动选择。'), findsNothing);
    });
  });

  group('编辑器 MCP 组件', () {
    testWidgets('McpEditorToolbarChip 为无文字紧凑图标按钮并按状态切换 tooltip', (tester) async {
      setTestSurface(tester, size: const Size(900, 400));
      var taps = 0;
      Future<void> pumpChip({
        required bool isAuthorized,
        bool hasActiveSession = false,
        bool serviceEnabled = true,
      }) {
        return tester.pumpWidget(
          wrapAgentWidget(
            Align(
              alignment: Alignment.topLeft,
              child: McpEditorToolbarChip(
                isAuthorized: isAuthorized,
                hasActiveSession: hasActiveSession,
                serviceEnabled: serviceEnabled,
                onPressed: () => taps++,
              ),
            ),
            scrollable: false,
          ),
        );
      }

      AkIconButton chip() => tester.widget<AkIconButton>(
        find.byKey(const Key('mcp-editor-toolbar-chip')),
      );

      await pumpChip(isAuthorized: false);
      expect(find.byType(AkIconButton), findsOneWidget);
      expect(find.byType(Text), findsNothing);
      expect(chip().icon, Icons.hub_outlined);
      expect(chip().tooltip, 'MCP 未授权当前作品（点击授权）');
      expect(chip().selected, isFalse);
      expect(find.byType(AkPulseDot), findsNothing);

      await pumpChip(isAuthorized: false, serviceEnabled: false);
      expect(chip().tooltip, 'MCP 未启用（点击查看）');

      await pumpChip(isAuthorized: true);
      expect(chip().tooltip, 'MCP 已授权当前作品（点击管理）');
      expect(chip().selected, isTrue);

      await pumpChip(
        isAuthorized: true,
        hasActiveSession: true,
        serviceEnabled: false,
      );
      expect(chip().tooltip, 'MCP 外部编辑中（点击管理）');
      expect(chip().selected, isTrue);
      expect(find.byType(AkPulseDot), findsOneWidget);
      expect(find.byType(Text), findsNothing);

      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      expect(taps, 1);
    });

    testWidgets('作品授权弹窗提示未启用、单开关授权与撤权且无权限切换', (tester) async {
      setTestSurface(tester, size: const Size(1000, 1200));
      final authCalls = <String>[];
      final revokes = <String>[];
      final takeovers = <String>[];
      var openedSettings = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          Builder(
            builder: (context) => Align(
              alignment: Alignment.topLeft,
              child: AkButton(
                key: const Key('open-auth-dialog'),
                label: 'open',
                onPressed: () => showMcpProjectAuthDialog(
                  context: context,
                  projectId: 'p1',
                  projectTitle: '泰拉编年史',
                  config: const AiMcpConfig(),
                  runtimeState: McpServerRuntimeState.stopped,
                  activeSessions: const [
                    McpActiveSessionView(
                      sessionId: 's1',
                      clientName: 'Claude Code',
                      boundProjectId: 'p1',
                      boundProjectTitle: '泰拉编年史',
                      canWrite: true,
                      writeCount: 2,
                      isEditing: true,
                    ),
                    McpActiveSessionView(
                      sessionId: 's2',
                      clientName: 'Cursor',
                      boundProjectId: 'p1',
                      boundProjectTitle: '泰拉编年史',
                      canWrite: true,
                      isEditing: false,
                    ),
                    McpActiveSessionView(
                      sessionId: 's3',
                      clientName: 'Zed',
                      boundProjectId: 'p2',
                      boundProjectTitle: '其他作品',
                    ),
                  ],
                  onAuthorizeProject: authCalls.add,
                  onRevokeProject: revokes.add,
                  onStopAndTakeOverSession: takeovers.add,
                  onOpenMcpSettings: () => openedSettings++,
                ),
              ),
            ),
          ),
          scrollable: false,
        ),
      );

      await tester.tap(find.byKey(const Key('open-auth-dialog')));
      await tester.pumpAndSettle();
      expect(find.text('MCP 作品授权'), findsOneWidget);
      expect(find.text('泰拉编年史'), findsOneWidget);
      expect(find.text('未启用'), findsOneWidget);
      expect(find.textContaining('桌面 MCP 服务尚未启用'), findsOneWidget);

      // 只展示绑定本作品的会话。
      expect(find.text('绑定本作品的外部会话'), findsOneWidget);
      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Cursor'), findsOneWidget);
      expect(find.text('Zed'), findsNothing);
      expect(find.text('编辑中'), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      expect(
        find.byKey(const Key('mcp-auth-dialog-takeover-s2')),
        findsNothing,
      );
      await tapKey(tester, 'mcp-auth-dialog-takeover-s1');
      expect(takeovers, ['s1']);
      // 开启授权直接授权当前作品，不再有可写/只读切换。
      expect(find.byKey(const Key('mcp-auth-dialog-writable')), findsNothing);
      expect(find.byKey(const Key('mcp-auth-dialog-readonly')), findsNothing);
      expect(find.text('可写（默认）'), findsNothing);
      expect(find.text('只读'), findsNothing);

      await tapKey(tester, 'mcp-auth-dialog-toggle');
      expect(authCalls, ['p1']);
      expect(find.byKey(const Key('mcp-auth-dialog-writable')), findsNothing);
      expect(find.byKey(const Key('mcp-auth-dialog-readonly')), findsNothing);

      // 关闭授权回退为撤销。
      await tapKey(tester, 'mcp-auth-dialog-toggle');
      expect(revokes, ['p1']);

      // 通过「前往设置」入口关闭弹窗并回调。
      await tapKey(tester, 'mcp-auth-dialog-go-settings-notice');
      expect(openedSettings, 1);
      expect(find.byType(AkDialog), findsNothing);
    });

    testWidgets('作品授权弹窗已授权时直接展示开关与完整设置入口', (tester) async {
      setTestSurface(tester, size: const Size(1000, 1200));
      final authCalls = <String>[];
      final revokes = <String>[];
      var openedSettings = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          Builder(
            builder: (context) => Align(
              alignment: Alignment.topLeft,
              child: AkButton(
                key: const Key('open-auth-dialog'),
                label: 'open',
                onPressed: () => showMcpProjectAuthDialog(
                  context: context,
                  projectId: 'p1',
                  projectTitle: '泰拉编年史',
                  config: const AiMcpConfig(enabled: true)
                      .withProjectGrant('p1'),
                  runtimeState: McpServerRuntimeState.running,
                  onAuthorizeProject: authCalls.add,
                  onRevokeProject: revokes.add,
                  onOpenMcpSettings: () => openedSettings++,
                ),
              ),
            ),
          ),
          scrollable: false,
        ),
      );

      await tester.tap(find.byKey(const Key('open-auth-dialog')));
      await tester.pumpAndSettle();
      expect(find.text('运行中'), findsOneWidget);
      expect(find.textContaining('桌面 MCP 服务尚未启用'), findsNothing);
      expect(find.byKey(const Key('mcp-auth-dialog-writable')), findsNothing);
      expect(find.byKey(const Key('mcp-auth-dialog-readonly')), findsNothing);

      await tapKey(tester, 'mcp-auth-dialog-toggle');
      expect(revokes, ['p1']);
      expect(authCalls, isEmpty);

      await tapKey(tester, 'mcp-auth-dialog-open-settings');
      expect(openedSettings, 1);
      expect(find.byType(AkDialog), findsNothing);
    });

    testWidgets('协作横幅展示客户端、步数以及停止并接管操作', (tester) async {
      setTestSurface(tester, size: const Size(1000, 600));
      var takeovers = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          Align(
            alignment: Alignment.topLeft,
            child: McpActiveCollaborationBanner(
              clientName: 'Claude Code',
              writeCount: 4,
              editReason: '更新第二幕对白',
              onStopAndTakeOver: () => takeovers++,
            ),
          ),
          scrollable: false,
        ),
      );

      expect(
        find.text('Claude Code 外部编辑中，已提交 4 步 · 更新第二幕对白'),
        findsOneWidget,
      );
      await tapKey(tester, 'mcp-collaboration-takeover', settle: false);
      await tester.pump();
      expect(takeovers, 1);

      await tester.pumpWidget(
        wrapAgentWidget(
          Align(
            alignment: Alignment.topLeft,
            child: McpActiveCollaborationBanner(
              clientName: 'Cursor',
              writeCount: 0,
            ),
          ),
          scrollable: false,
        ),
      );
      expect(find.text('Cursor 外部编辑中，已提交 0 步'), findsOneWidget);
    });
  });
}

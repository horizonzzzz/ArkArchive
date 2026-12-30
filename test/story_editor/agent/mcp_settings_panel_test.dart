import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_editor_widgets.dart';
import 'package:arknights_story_player/story_editor/agent/mcp_settings_panel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

void main() {
  group('McpSettingsPanel', () {
    testWidgets('未启用状态展示开关与端口校验，非法端口不回调', (tester) async {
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
      expect(find.text('http://127.0.0.1:38471/mcp'), findsOneWidget);
      await tapKey(tester, 'mcp-copy-endpoint');
      expect(copyEndpoint, 1);

      await tapKey(tester, 'mcp-enabled-switch');
      expect(enabled, isTrue);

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

      // 外部配置变化后端口输入框同步。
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
    });

    testWidgets('运行中展示地址、异常信息、令牌脱敏与客户端配置复制', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      var copyConfigCalls = 0;
      var copyToken = 0;
      var rotate = 0;
      const token = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijk01234';
      const endpoint = 'http://127.0.0.1:38471/mcp';
      const clientJson =
          '{"mcpServers":{"ark-archive":{"url":"http://127.0.0.1:38471/mcp"}}}';
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(enabled: true),
            runtimeState: McpServerRuntimeState.running,
            endpointUrl: endpoint,
            bearerToken: token,
            clientConfigJson: clientJson,
            projects: const [],
            activeSessions: const [],
            onCopyConfig: () => copyConfigCalls = (copyConfigCalls) + 1,
            onCopyToken: () => copyToken++,
            onRotateToken: () => rotate++,
          ),
        ),
      );

      expect(find.text('运行中'), findsOneWidget);
      expect(find.text(endpoint), findsOneWidget);
      expect(find.text('连接配置与令牌'), findsOneWidget);
      expect(find.text(clientJson), findsOneWidget);
      expect(find.text(token), findsNothing);

      await tapKey(tester, 'mcp-token-toggle');
      expect(find.text(token), findsOneWidget);
      await tapKey(tester, 'mcp-token-toggle');
      expect(find.text(token), findsNothing);

      await tapKey(tester, 'mcp-token-copy');
      expect(copyToken, 1);
      await tapKey(tester, 'mcp-token-rotate');
      expect(rotate, 1);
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
            bearerToken: token,
            projects: const [],
            activeSessions: const [],
          ),
        ),
      );
      expect(find.text('异常'), findsOneWidget);
      expect(find.text('端口 38471 已被占用'), findsOneWidget);
    });

    testWidgets('作品授权默认可写、可切只读与取消授权，空态提示', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      final calls = <String>[];
      final revokes = <String>[];
      await tester.pumpWidget(
        wrapAgentWidget(
          McpSettingsPanel(
            config: const AiMcpConfig(
              authorizedProjects: <String, AiMcpProjectGrantConfig>{
                'p1': AiMcpProjectGrantConfig(projectId: 'p1'),
                'p2': AiMcpProjectGrantConfig(projectId: 'p2', canWrite: false),
              },
            ),
            runtimeState: McpServerRuntimeState.stopped,
            projects: const [
              McpProjectEntryView(
                projectId: 'p1',
                title: '泰拉编年史',
                isOpenInEditor: true,
                isAuthorized: true,
                canWrite: true,
                hasActiveWriterSession: true,
              ),
              McpProjectEntryView(
                projectId: 'p2',
                title: '罗德岛日志',
                isAuthorized: true,
                canWrite: false,
              ),
              McpProjectEntryView(projectId: 'p3', title: '未授权作品'),
            ],
            activeSessions: const [],
            onAuthorizeProject: (projectId, {required canWrite}) =>
                calls.add('$projectId:$canWrite'),
            onRevokeProject: revokes.add,
          ),
        ),
      );

      expect(find.text('泰拉编年史'), findsOneWidget);
      expect(find.text('当前打开'), findsOneWidget);
      expect(find.text('外部编辑中'), findsOneWidget);
      expect(find.text('罗德岛日志'), findsOneWidget);

      // 未授权作品打开时默认以可写授权。
      await tapKey(tester, 'mcp-project-auth-p3', settle: false);
      await tester.pump();
      expect(calls, ['p3:true']);

      // 已授权作品可切换只读 / 可写。
      await tapKey(tester, 'mcp-project-readonly-p1', settle: false);
      await tester.pump();
      expect(calls.last, 'p1:false');
      await tapKey(tester, 'mcp-project-writable-p2', settle: false);
      await tester.pump();
      expect(calls.last, 'p2:true');

      // 关闭开关即撤销授权。
      await tapKey(tester, 'mcp-project-auth-p1', settle: false);
      await tester.pump();
      expect(revokes, ['p1']);
    });

    testWidgets('无作品时展示空态；目录白名单可添加与移除；协作开关回调', (tester) async {
      setTestSurface(tester, size: const Size(1280, 2600));
      final removed = <String>[];
      var added = 0;
      bool? followFocus;
      bool? allowImage;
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
            onFollowFocusChanged: (value) => followFocus = value,
            onAllowImageReturnChanged: (value) => allowImage = value,
          ),
        ),
      );

      expect(find.text('暂无本地作品'), findsOneWidget);
      expect(find.text('/tmp/assets'), findsOneWidget);
      expect(find.text('/data/music'), findsOneWidget);

      await tapKey(tester, 'mcp-remove-import-dir-1');
      expect(removed, ['/data/music']);
      await tapKey(tester, 'mcp-add-import-dir');
      expect(added, 1);

      await tapKey(tester, 'mcp-follow-focus-switch');
      expect(followFocus, isFalse);
      await tapKey(tester, 'mcp-allow-image-return-switch');
      expect(allowImage, isFalse);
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
              ),
              McpActiveSessionView(
                sessionId: 's2',
                clientName: 'Cursor',
                boundProjectId: 'p2',
                boundProjectTitle: '罗德岛日志',
                canWrite: false,
              ),
            ],
            onStopAndTakeOverSession: (id) => actions.add('takeover:$id'),
            onRevokeSession: (id) => actions.add('revoke:$id'),
          ),
        ),
      );

      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('Cursor'), findsOneWidget);
      expect(find.text('绑定作品：泰拉编年史'), findsOneWidget);
      expect(find.text('已写 3 次'), findsOneWidget);
      expect(find.text('绑定作品：罗德岛日志'), findsOneWidget);
      expect(find.text('已写 0 次'), findsOneWidget);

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
  });

  group('编辑器 MCP 组件', () {
    testWidgets('McpEditorToolbarChip 按状态展示文案并可点击', (tester) async {
      setTestSurface(tester, size: const Size(900, 400));
      var taps = 0;
      Future<void> pumpChip({
        required bool isAuthorized,
        required bool canWrite,
        bool hasActiveSession = false,
        bool serviceEnabled = true,
      }) {
        return tester.pumpWidget(
          wrapAgentWidget(
            Align(
              alignment: Alignment.topLeft,
              child: McpEditorToolbarChip(
                isAuthorized: isAuthorized,
                canWrite: canWrite,
                hasActiveSession: hasActiveSession,
                serviceEnabled: serviceEnabled,
                onPressed: () => taps++,
              ),
            ),
            scrollable: false,
          ),
        );
      }

      await pumpChip(isAuthorized: false, canWrite: false);
      expect(find.text('MCP 未授权'), findsOneWidget);

      await pumpChip(
        isAuthorized: false,
        canWrite: false,
        serviceEnabled: false,
      );
      expect(find.text('MCP 未启用'), findsOneWidget);

      await pumpChip(isAuthorized: true, canWrite: true);
      expect(find.text('MCP 可写'), findsOneWidget);

      await pumpChip(isAuthorized: true, canWrite: false);
      expect(find.text('MCP 只读'), findsOneWidget);

      await pumpChip(
        isAuthorized: true,
        canWrite: true,
        hasActiveSession: true,
        serviceEnabled: false,
      );
      expect(find.text('MCP 外部编辑中'), findsOneWidget);

      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      await tapKey(tester, 'mcp-editor-toolbar-chip', settle: false);
      await tester.pump();
      expect(taps, 5);
    });

    testWidgets('作品授权弹窗提示未启用、默认可写授权、只读切换与接管', (tester) async {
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
                    ),
                    McpActiveSessionView(
                      sessionId: 's2',
                      clientName: 'Cursor',
                      boundProjectId: 'p2',
                      boundProjectTitle: '其他作品',
                    ),
                  ],
                  onAuthorizeProject: (id, {required canWrite}) =>
                      authCalls.add('$id:$canWrite'),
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
      expect(find.text('Cursor'), findsNothing);
      await tapKey(tester, 'mcp-auth-dialog-takeover-s1');
      expect(takeovers, ['s1']);

      // 开启授权默认直接可写。
      await tapKey(tester, 'mcp-auth-dialog-toggle');
      expect(authCalls, ['p1:true']);
      await tapKey(tester, 'mcp-auth-dialog-readonly');
      expect(authCalls, ['p1:true', 'p1:false']);
      await tapKey(tester, 'mcp-auth-dialog-writable');
      expect(authCalls, ['p1:true', 'p1:false', 'p1:true']);

      // 关闭授权回退为撤销。
      await tapKey(tester, 'mcp-auth-dialog-toggle');
      expect(revokes, ['p1']);

      // 通过「前往设置」入口关闭弹窗并回调。
      await tapKey(tester, 'mcp-auth-dialog-go-settings-notice');
      expect(openedSettings, 1);
      expect(find.byType(AkDialog), findsNothing);
    });

    testWidgets('作品授权弹窗已授权时直接展示权限切换与完整设置入口', (tester) async {
      setTestSurface(tester, size: const Size(1000, 1200));
      final authCalls = <String>[];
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
                  onAuthorizeProject: (id, {required canWrite}) =>
                      authCalls.add('$id:$canWrite'),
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
      expect(find.byKey(const Key('mcp-auth-dialog-writable')), findsOneWidget);
      expect(find.byKey(const Key('mcp-auth-dialog-readonly')), findsOneWidget);

      await tapKey(tester, 'mcp-auth-dialog-readonly');
      expect(authCalls, ['p1:false']);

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
              onStopAndTakeOver: () => takeovers++,
            ),
          ),
          scrollable: false,
        ),
      );

      expect(find.text('Claude Code 外部编辑中，已提交 4 步'), findsOneWidget);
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
              canWrite: false,
            ),
          ),
          scrollable: false,
        ),
      );
      expect(find.text('Cursor 外部只读协作中，已提交 0 步'), findsOneWidget);
    });
  });
}

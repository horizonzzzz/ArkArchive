import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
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
      body: SizedBox(width: 1100, height: 820, child: child),
    ),
  );
}

void _setSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _enterInput(
  WidgetTester tester,
  Key key,
  String text,
) async {
  await tester.enterText(
    find.descendant(
      of: find.byKey(key),
      matching: find.byType(EditableText),
    ),
    text,
  );
  await tester.pump();
}

void main() {
  testWidgets('顶部状态栏展示副本、可写范围、活跃选区与停止按钮', (tester) async {
    _setSurface(tester);
    var stopped = 0;
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '雨夜副本 v2',
          writableScopeLabel: '场景 1 / 分镜 2-4',
          activeContext: const EditorActiveContext(
            sceneRef: 'scene:1',
            beatRef: 'beat:2',
            playheadTimeMs: 65000,
            commandRefs: ['cmd:1'],
          ),
          isRunning: true,
          onStop: () => stopped++,
        ),
      ),
    );

    expect(find.text('雨夜副本 v2'), findsOneWidget);
    expect(find.textContaining('可写范围：场景 1 / 分镜 2-4'), findsOneWidget);
    expect(find.textContaining('场景 scene:1'), findsOneWidget);
    expect(find.textContaining('分镜 beat:2'), findsOneWidget);
    expect(find.textContaining('时间码 1:05'), findsOneWidget);
    expect(find.textContaining('选区 1 条'), findsOneWidget);
    expect(find.text('运行中'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-chat-stop')));
    await tester.pump();
    expect(stopped, 1);
  });

  testWidgets('附件超过 6 个时显示拦截提示并禁用发送', (tester) async {
    _setSurface(tester);
    var sent = 0;
    final attachments = [
      for (var i = 0; i < 7; i++)
        AgentAttachmentDraft(
          id: 'a$i',
          fileName: 'image_$i.png',
          sizeBytes: 1024 * (i + 1),
          usages: const {
            AttachmentUsage.understandingReference,
            AttachmentUsage.imageReference,
          },
          assetCategory: AgentAssetCategory.character,
          targetBeatHint: 'beat:$i',
        ),
    ];

    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '副本',
          writableScopeLabel: '整部作品',
          onStop: () {},
          draftAttachments: attachments,
          onSend: (_, _) => sent++,
        ),
      ),
    );
    await tester.pump();

    expect(
      find.text('单条消息最多 6 个文件，请分批发送'),
      findsOneWidget,
    );
    expect(find.textContaining('image_0.png'), findsOneWidget);
    expect(find.textContaining('目标分镜 beat:0'), findsOneWidget);

    await _enterInput(tester, const Key('agent-chat-input'), '请调整这里');
    final send = tester.widget<AkButton>(
      find.byKey(const Key('agent-chat-send')),
    );
    expect(send.onPressed, isNull);
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await tester.pump();
    expect(sent, 0);
  });

  testWidgets('未超限时可发送并提交文本与附件；附件用途可切换、可移除', (tester) async {
    _setSurface(tester);
    String? sentText;
    List<AgentAttachmentDraft>? sentAttachments;
    Set<AttachmentUsage>? updatedUsages;
    String? removedId;
    var currentDraft = const AgentAttachmentDraft(
      id: 'a1',
      fileName: 'hero.png',
      sizeBytes: 2048,
      usages: {AttachmentUsage.understandingReference},
      assetCategory: AgentAssetCategory.character,
    );

    await tester.pumpWidget(
      _wrap(
        StatefulBuilder(
          builder: (context, setState) => AgentChatPanel(
            workingCopyName: '副本',
            writableScopeLabel: '整部作品',
            onStop: () {},
            draftAttachments: [currentDraft],
            onSend: (text, attachments) {
              sentText = text;
              sentAttachments = attachments;
            },
            onRemoveAttachment: (id) => removedId = id,
            onUpdateAttachmentUsages: (_, usages) {
              updatedUsages = usages;
              setState(() => currentDraft = currentDraft.copyWith(usages: usages));
            },
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const Key('agent-attachment-a1-usage-imageReference')),
    );
    await tester.pump();
    await tester.tap(
      find.byKey(const Key('agent-attachment-a1-usage-understandingReference')),
    );
    await tester.pump();
    expect(updatedUsages, {AttachmentUsage.imageReference});

    await _enterInput(tester, const Key('agent-chat-input'), '  调整第 2 镜  ');
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await tester.pump();
    expect(sentText, '调整第 2 镜');
    expect(sentAttachments, hasLength(1));

    await tester.tap(find.byKey(const Key('agent-attachment-remove-a1')));
    await tester.pump();
    expect(removedId, 'a1');
  });

  testWidgets('约束清单区分硬要求、偏好与推断', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '副本',
          writableScopeLabel: '整部作品',
          onStop: () {},
          checklist: const [
            AgentShotChecklistItem(
              id: 'c1',
              label: '不得改变角色立绘',
              kind: AgentShotChecklistKind.hardRequirement,
            ),
            AgentShotChecklistItem(
              id: 'c2',
              label: '偏向冷色调',
              kind: AgentShotChecklistKind.preference,
              completed: true,
            ),
            AgentShotChecklistItem(
              id: 'c3',
              label: '可能需要雨声',
              kind: AgentShotChecklistKind.inference,
            ),
          ],
        ),
      ),
    );

    expect(find.text('分镜与约束清单'), findsOneWidget);
    expect(find.text('硬要求'), findsOneWidget);
    expect(find.text('偏好'), findsOneWidget);
    expect(find.text('推断'), findsOneWidget);
    expect(find.text('不得改变角色立绘'), findsOneWidget);
    expect(find.text('偏向冷色调'), findsOneWidget);
    expect(find.text('可能需要雨声'), findsOneWidget);
  });

  testWidgets('对话流渲染消息、试播时间码与内嵌生图提议卡', (tester) async {
    _setSurface(tester);
    var confirmed = 0;
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '副本',
          writableScopeLabel: '整部作品',
          onStop: () {},
          messages: const [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '已生成试播预览。',
              toolSummary: 'write_commands × 2',
              previewTimecode: '00:12',
              previewFrameNote: '帧 #36',
            ),
          ],
          proposalActions: AgentProposalActions(onConfirm: () => confirmed++),
        ),
      ),
    );

    expect(find.text('已生成试播预览。'), findsOneWidget);
    expect(find.textContaining('工具：write_commands × 2'), findsOneWidget);
    expect(find.textContaining('试播时间码 00:12'), findsOneWidget);
    expect(find.textContaining('帧缩略图：帧 #36'), findsOneWidget);
  });

  testWidgets('交付卡展示验证结论并触发 6 个交付动作', (tester) async {
    _setSurface(tester);
    final calls = <String>[];
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '副本',
          writableScopeLabel: '整部作品',
          onStop: () {},
          deliverySummary: const AgentDeliverySummary(
            versionLabel: 'v3',
            statusLabel: '待合并',
            warnings: ['第 3 镜时长超出 0.4 秒'],
            visuallyVerified: true,
            manualReviewNote: '请人工确认角色表情。',
          ),
          onPlay: () => calls.add('play'),
          onCompareBeforeAfter: () => calls.add('compare'),
          onLocateIssue: () => calls.add('locate'),
          onMergeToOriginal: () => calls.add('merge'),
          onSaveAsNew: () => calls.add('saveAsNew'),
          onDiscardCopy: () => calls.add('discard'),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('交付摘要'), findsOneWidget);
    expect(find.text('v3'), findsOneWidget);
    expect(find.text('待合并'), findsOneWidget);
    expect(find.textContaining('已完成视觉验证'), findsOneWidget);
    expect(find.textContaining('第 3 镜时长超出 0.4 秒'), findsOneWidget);
    expect(find.textContaining('待人工复核：请人工确认角色表情。'), findsOneWidget);

    for (final key in [
      'agent-delivery-play',
      'agent-delivery-compare',
      'agent-delivery-locate',
      'agent-delivery-merge',
      'agent-delivery-save-as-new',
      'agent-delivery-discard-copy',
    ]) {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.tap(find.byKey(Key(key)));
      await tester.pump();
    }
    expect(calls, ['play', 'compare', 'locate', 'merge', 'saveAsNew', 'discard']);
  });

  testWidgets('窄屏 compact 模式可正常渲染', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '窄屏副本',
          writableScopeLabel: '场景 1',
          onStop: () {},
          isCompact: true,
          checklist: const [
            AgentShotChecklistItem(
              id: 'c1',
              label: '保留旁白',
              kind: AgentShotChecklistKind.hardRequirement,
            ),
          ],
          deliverySummary: const AgentDeliverySummary(
            versionLabel: 'v1',
            statusLabel: '草稿',
          ),
        ),
      ),
    );
    expect(find.text('窄屏副本'), findsOneWidget);
    expect(find.text('分镜与约束清单'), findsOneWidget);
    expect(find.text('交付摘要'), findsOneWidget);
  });
}

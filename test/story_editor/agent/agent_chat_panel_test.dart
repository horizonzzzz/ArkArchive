import 'dart:convert';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/agent_markdown.dart';
import 'package:arknights_story_player/story_editor/agent/attachment_usage_proposal_card.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final Uint8List _pngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Widget _wrap(Widget child, {double width = 420, double height = 760}) {
  return MaterialApp(
    theme: buildAppTheme(light: false),
    builder: (context, inner) => AkControlTheme(
      colors: AkSemantic.dark,
      child: inner ?? const SizedBox.shrink(),
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, height: height, child: child),
      ),
    ),
  );
}

void _testWidgets(
  String description,
  WidgetTesterCallback callback, [
  TargetPlatform platform = TargetPlatform.windows,
]) {
  testWidgets(
    description,
    callback,
    variant: TargetPlatformVariant.only(platform),
  );
}

void _setSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

AgentChatPanel _panel({
  Key? key,
  bool showHeader = false,
  bool showContextChip = false,
  bool isRunning = false,
  bool? isWorking,
  String? statusLabel,
  EditorActiveContext? activeContext,
  List<AgentChatMessageView> messages = const [],
  AgentTurnChangeSummary? turnSummary,
  AgentDeliverySummary? deliverySummary,
  List<AgentAttachmentDraft> draftAttachments = const [],
  int maxAttachments = 6,
  VoidCallback? onStop,
  void Function(String, List<AgentAttachmentDraft>)? onSend,
  VoidCallback? onAddAttachment,
  ValueChanged<String>? onRemoveAttachment,
  void Function(String, Set<AttachmentUsage>)? onUpdateAttachmentUsages,
  AgentAttachmentUsageActions attachmentUsageActions =
      const AgentAttachmentUsageActions(),
  VoidCallback? onPlay,
  VoidCallback? onCompareBeforeAfter,
  VoidCallback? onLocateIssue,
  VoidCallback? onLocateChanges,
  VoidCallback? onUndoTurn,
  VoidCallback? onRestoreSnapshot,
  VoidCallback? onMergeToOriginal,
  VoidCallback? onSaveAsNew,
  VoidCallback? onDiscardCopy,
  VoidCallback? onClearError,
  String? errorBanner,
  void Function(String, String)? onLinkTap,
  List<String> reasoningEfforts = const [],
  String? reasoningEffort,
  ValueChanged<String>? onReasoningEffortChanged,
  List<AgentModelSwitchOption> modelSwitchOptions = const [],
  String? activeModelSwitchValue,
  ValueChanged<AgentModelSwitchOption>? onModelSwitchSelected,
  VoidCallback? onManageModels,
  String? modelSwitchNotice,
  String? staleProjectNotice,
  VoidCallback? onDismissStaleProjectNotice,
}) {
  return AgentChatPanel(
    key: key,
    workingCopyName: '雨夜副本 v2',
    writableScopeLabel: '场景 1 / 分镜 2-4',
    onStop: onStop ?? () {},
    showHeader: showHeader,
    showContextChip: showContextChip,
    isRunning: isRunning,
    isWorking: isWorking,
    statusLabel: statusLabel,
    activeContext: activeContext,
    messages: messages,
    turnSummary: turnSummary,
    deliverySummary: deliverySummary,
    draftAttachments: draftAttachments,
    maxAttachments: maxAttachments,
    onSend: onSend,
    onAddAttachment: onAddAttachment,
    onRemoveAttachment: onRemoveAttachment,
    onUpdateAttachmentUsages: onUpdateAttachmentUsages,
    attachmentUsageActions: attachmentUsageActions,
    onPlay: onPlay,
    onCompareBeforeAfter: onCompareBeforeAfter,
    onLocateIssue: onLocateIssue,
    onLocateChanges: onLocateChanges,
    onUndoTurn: onUndoTurn,
    onRestoreSnapshot: onRestoreSnapshot,
    onMergeToOriginal: onMergeToOriginal,
    onSaveAsNew: onSaveAsNew,
    onDiscardCopy: onDiscardCopy,
    onClearError: onClearError,
    errorBanner: errorBanner,
    onLinkTap: onLinkTap,
    reasoningEfforts: reasoningEfforts,
    reasoningEffort: reasoningEffort,
    onReasoningEffortChanged: onReasoningEffortChanged,
    modelSwitchOptions: modelSwitchOptions,
    activeModelSwitchValue: activeModelSwitchValue,
    onModelSwitchSelected: onModelSwitchSelected,
    onManageModels: onManageModels,
    modelSwitchNotice: modelSwitchNotice,
    staleProjectNotice: staleProjectNotice,
    onDismissStaleProjectNotice: onDismissStaleProjectNotice,
  );
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

String _renderedText(WidgetTester tester) {
  final buffer = StringBuffer();
  for (final widget in tester.widgetList<SelectableText>(
    find.byType(SelectableText),
  )) {
    if (widget.data != null) buffer.writeln(widget.data);
    if (widget.textSpan != null) buffer.writeln(widget.textSpan!.toPlainText());
  }
  for (final widget in tester.widgetList<RichText>(find.byType(RichText))) {
    buffer.writeln(widget.text.toPlainText());
  }
  for (final widget in tester.widgetList<Text>(find.byType(Text))) {
    if (widget.data != null) buffer.writeln(widget.data);
    if (widget.textSpan != null) buffer.writeln(widget.textSpan!.toPlainText());
  }
  return buffer.toString();
}

void main() {
  // 桌面与移动行为由 TargetPlatformVariant 控制，测试体结束前自动还原。
  _testWidgets('默认不渲染重复顶部头部，空闲时不出现停止按钮', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(_wrap(_panel()));
    expect(find.byKey(const Key('agent-chat-header')), findsNothing);
    expect(find.byKey(const Key('agent-chat-working-copy')), findsNothing);
    expect(find.byKey(const Key('agent-chat-stop')), findsNothing);
    expect(find.byKey(const Key('agent-chat-send')), findsOneWidget);
  });

  _testWidgets('无消息时展示实时直改语义的空态文案', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(_wrap(_panel()));
    expect(find.text('还没有对话'), findsOneWidget);
    expect(find.text('描述你想修改的分镜或剧情，助手会实时修改当前作品并支持撤回。'), findsOneWidget);
  });

  _testWidgets('可选头部为 40px 单行且绝不包含停止按钮', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('idle'),
          showHeader: true,
          activeContext: const EditorActiveContext(
            sceneRef: 's1',
            beatRef: 'b2',
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('agent-chat-header')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('agent-chat-header'))).height,
      40,
    );
    expect(find.text('雨夜副本 v2'), findsOneWidget);
    expect(find.byKey(const Key('agent-chat-stop')), findsNothing);

    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('running'),
          showHeader: true,
          isRunning: true,
          statusLabel: '运行中',
        ),
      ),
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('agent-chat-header')),
        matching: find.byKey(const Key('agent-chat-stop')),
      ),
      findsNothing,
    );
    expect(find.byKey(const Key('agent-chat-stop')), findsOneWidget);
  });

  _testWidgets('双态主按钮：空闲禁用空文本，有附件无文字可发送', (tester) async {
    _setSurface(tester);
    String? sentText;
    List<AgentAttachmentDraft>? sentAttachments;
    await tester.pumpWidget(
      _wrap(
        _panel(
          onSend: (text, attachments) {
            sentText = text;
            sentAttachments = attachments;
          },
        ),
      ),
    );
    expect(find.byKey(const Key('agent-chat-primary-action')), findsOneWidget);
    expect(find.text('发送'), findsOneWidget);
    expect(
      tester
          .widget<AkButton>(find.byKey(const Key('agent-chat-send')))
          .onPressed,
      isNull,
    );
    expect(find.byKey(const Key('agent-chat-stop')), findsNothing);

    final draft = AgentAttachmentDraft(
      id: 'a1',
      fileName: '参考.txt',
      sizeBytes: 12,
      mimeType: 'text/plain',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('with-attachment'),
          draftAttachments: [draft],
          onSend: (text, attachments) {
            sentText = text;
            sentAttachments = attachments;
          },
        ),
      ),
    );
    final sendButton = tester.widget<AkButton>(
      find.byKey(const Key('agent-chat-send')),
    );
    expect(sendButton.onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('agent-chat-send')));
    await tester.pump();
    expect(sentText, '');
    expect(sentAttachments, isNotNull);
    expect(sentAttachments!.single.id, 'a1');
  });

  _testWidgets('双态主按钮：运行中切换为停止且点击触发 onStop', (tester) async {
    _setSurface(tester);
    var stopped = 0;
    await tester.pumpWidget(
      _wrap(
        _panel(isRunning: true, statusLabel: '运行中', onStop: () => stopped++),
      ),
    );
    expect(find.byKey(const Key('agent-chat-send')), findsNothing);
    expect(find.text('发送'), findsNothing);
    expect(find.byKey(const Key('agent-chat-stop')), findsOneWidget);
    expect(find.text('停止'), findsOneWidget);
    final stopButton = tester.widget<AkButton>(
      find.byKey(const Key('agent-chat-stop')),
    );
    expect(stopButton.variant, AkButtonVariant.danger);
    await tester.tap(find.byKey(const Key('agent-chat-stop')));
    await tester.pump();
    expect(stopped, 1);
  });

  _testWidgets('桌面端 Enter 发送、Shift+Enter 换行', (tester) async {
    _setSurface(tester);
    final sent = <String>[];
    await tester.pumpWidget(_wrap(_panel(onSend: (text, _) => sent.add(text))));
    final input = find.byKey(const Key('agent-chat-input'));
    await tester.tap(input);
    await tester.pump();
    await tester.enterText(input, '请修改第二镜');
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, ['请修改第二镜']);

    await tester.enterText(input, '第一行');
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(sent.length, 1);
    expect(tester.widget<TextField>(input).controller!.text, '第一行\n');
  });

  _testWidgets('IME 组合输入期间 Enter 不发送，上屏后 Enter 发送', (tester) async {
    _setSurface(tester);
    final sent = <String>[];
    await tester.pumpWidget(_wrap(_panel(onSend: (text, _) => sent.add(text))));
    final input = find.byKey(const Key('agent-chat-input'));
    await tester.tap(input);
    await tester.pump();
    await tester.showKeyboard(input);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, isEmpty);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你好',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, ['你好']);
  });

  _testWidgets('IME 组合输入期间 Shift+Enter 不篡改预编辑内容', (tester) async {
    _setSurface(tester);
    final sent = <String>[];
    await tester.pumpWidget(_wrap(_panel(onSend: (text, _) => sent.add(text))));
    final input = find.byKey(const Key('agent-chat-input'));
    await tester.tap(input);
    await tester.pump();
    await tester.showKeyboard(input);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'ni',
        selection: TextSelection.collapsed(offset: 2),
        composing: TextRange(start: 0, end: 2),
      ),
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(sent, isEmpty);
    expect(tester.widget<TextField>(input).controller!.text, 'ni');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '你',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(sent, isEmpty);
    expect(tester.widget<TextField>(input).controller!.text, '你\n');
  });

  _testWidgets('移动端 Enter 不发送（保持换行）', (tester) async {
    _setSurface(tester);
    final sent = <String>[];
    await tester.pumpWidget(_wrap(_panel(onSend: (text, _) => sent.add(text))));
    final input = find.byKey(const Key('agent-chat-input'));
    await tester.tap(input);
    await tester.pump();
    await tester.enterText(input, '手机输入');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(sent, isEmpty);
    expect(find.byKey(const Key('agent-chat-send')), findsOneWidget);
  }, TargetPlatform.android);

  _testWidgets('运行中焦点在面板内按 Esc 触发 onStop', (tester) async {
    _setSurface(tester);
    var stopped = 0;
    await tester.pumpWidget(
      _wrap(_panel(isRunning: true, onStop: () => stopped++)),
    );
    await tester.tap(find.byKey(const Key('agent-chat-input')));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(stopped, 1);
  });

  _testWidgets('附件超过 6 个显示拦截提示并禁用发送，接近上限显示计数', (tester) async {
    _setSurface(tester);
    List<AgentAttachmentDraft> drafts(int count) => [
      for (var i = 0; i < count; i++)
        AgentAttachmentDraft(
          id: 'f$i',
          fileName: 'file$i.txt',
          sizeBytes: 10,
          mimeType: 'text/plain',
        ),
    ];

    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('six'),
          draftAttachments: drafts(6),
          onSend: (_, _) {},
        ),
      ),
    );
    expect(find.byKey(const Key('agent-chat-attachment-limit')), findsNothing);
    expect(find.text('6/6'), findsOneWidget);
    expect(
      tester
          .widget<AkButton>(find.byKey(const Key('agent-chat-send')))
          .onPressed,
      isNotNull,
    );

    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('seven'),
          draftAttachments: drafts(7),
          onSend: (_, _) {},
        ),
      ),
    );
    expect(
      find.byKey(const Key('agent-chat-attachment-limit')),
      findsOneWidget,
    );
    expect(find.text('单条消息最多 6 个文件，请分批发送'), findsOneWidget);
    expect(find.text('7/6'), findsOneWidget);
    expect(
      tester
          .widget<AkButton>(find.byKey(const Key('agent-chat-send')))
          .onPressed,
      isNull,
    );

    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('five'),
          draftAttachments: drafts(5),
          onSend: (_, _) {},
        ),
      ),
    );
    expect(find.text('5/6'), findsOneWidget);
  });

  _testWidgets('缩略图附件芯片渲染、用途切换与移除', (tester) async {
    _setSurface(tester);
    final image = AgentAttachmentDraft(
      id: 'img',
      fileName: 'scene.png',
      sizeBytes: 2048,
      mimeType: 'image/png',
      thumbnailBytes: _pngBytes,
      bytes: _pngBytes,
    );
    final audio = const AgentAttachmentDraft(
      id: 'aud',
      fileName: 'voice.mp3',
      sizeBytes: 4096,
      mimeType: 'audio/mpeg',
    );
    final text = const AgentAttachmentDraft(
      id: 'txt',
      fileName: 'notes.txt',
      sizeBytes: 128,
      mimeType: 'text/plain',
    );
    String? removedId;
    String? updatedId;
    Set<AttachmentUsage>? updatedUsages;

    await tester.pumpWidget(
      _wrap(
        _panel(
          draftAttachments: [image, audio, text],
          onRemoveAttachment: (id) => removedId = id,
          onUpdateAttachmentUsages: (id, usages) {
            updatedId = id;
            updatedUsages = usages;
          },
        ),
      ),
    );

    expect(find.byKey(const Key('agent-attachment-chip-img')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('agent-attachment-chip-img')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('agent-attachment-chip-aud')), findsOneWidget);
    expect(find.byKey(const Key('agent-attachment-chip-txt')), findsOneWidget);
    expect(find.text('voice.mp3'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-attachment-remove-img')));
    await tester.pump();
    expect(removedId, 'img');

    await tester.tap(find.byKey(const Key('agent-attachment-chip-img')));
    await tester.pumpAndSettle();
    expect(find.text('加入作品'), findsOneWidget);
    await tester.tap(find.text('加入作品'));
    await tester.pumpAndSettle();
    expect(updatedId, 'img');
    expect(updatedUsages, contains(AttachmentUsage.addToProject));
    expect(updatedUsages, contains(AttachmentUsage.understandingReference));
  });

  _testWidgets('图片附件芯片默认不显示外发关闭提示', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          draftAttachments: [
            AgentAttachmentDraft(
              id: 'img',
              fileName: 'scene.png',
              sizeBytes: 2048,
              mimeType: 'image/png',
              thumbnailBytes: _pngBytes,
            ),
          ],
        ),
      ),
    );
    expect(find.textContaining('仅本地加入作品'), findsNothing);
  });

  _testWidgets('上下文芯片展示并可关闭', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          showContextChip: true,
          activeContext: const EditorActiveContext(
            sceneRef: 's1',
            beatRef: 'b2',
            playheadTimeMs: 65000,
            commandRefs: ['cmd:1', 'cmd:2'],
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('agent-context-chip')), findsOneWidget);
    final label = find.textContaining('◎ s1 / b2 · 1:05 · 已选 2 条');
    expect(label, findsOneWidget);
    await tester.tap(find.byKey(const Key('agent-context-chip-dismiss')));
    await tester.pump();
    expect(find.byKey(const Key('agent-context-chip')), findsNothing);
  });

  _testWidgets('折叠式活动条：默认折叠，一级中文步骤与二级 JSON 可展开', (tester) async {
    _setSurface(tester);
    final clipboardCalls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') clipboardCalls.add(call);
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final group = AgentActivityGroup(
      id: 'g1',
      summary: '读取分镜并检查约束',
      durationMs: 2800,
      steps: [
        AgentActivityStep(
          id: 's1',
          label: '读取当前分镜',
          durationMs: 800,
          detailJson: '{"tool":"read_beat","beat":"b2"}',
          frameBytes: _pngBytes,
          frameTimecode: '0:02',
        ),
        const AgentActivityStep(
          id: 's2',
          label: '生成修改建议',
          status: AgentActivityStepStatus.warning,
          durationMs: 2000,
        ),
      ],
      previewFrames: [(frameId: 'f1', timecode: '0:05', bytes: _pngBytes)],
    );
    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '',
              activityGroup: group,
            ),
          ],
        ),
      ),
    );

    expect(find.byKey(const Key('agent-activity-g1')), findsOneWidget);
    expect(find.text('读取分镜并检查约束'), findsOneWidget);
    expect(find.text('2.8s'), findsOneWidget);
    expect(find.text('读取当前分镜'), findsNothing);
    expect(find.text('生成修改建议'), findsNothing);

    await tester.tap(find.byKey(const Key('agent-activity-g1')));
    await tester.pump();
    expect(find.text('读取当前分镜'), findsOneWidget);
    expect(find.text('生成修改建议'), findsOneWidget);
    expect(find.text('800ms'), findsOneWidget);
    expect(find.byKey(const Key('agent-activity-detail-s1')), findsNothing);
    expect(find.textContaining('read_beat'), findsNothing);

    await tester.tap(find.byKey(const Key('agent-activity-step-detail-s1')));
    await tester.pump();
    expect(find.byKey(const Key('agent-activity-detail-s1')), findsOneWidget);
    final detailText = tester.widget<SelectableText>(
      find.descendant(
        of: find.byKey(const Key('agent-activity-detail-s1')),
        matching: find.byType(SelectableText),
      ),
    );
    expect(detailText.data, contains('read_beat'));
    expect(find.byKey(const Key('agent-activity-copy-s1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-activity-copy-s1')));
    await tester.pump();
    expect(clipboardCalls, isNotEmpty);
    expect(
      (clipboardCalls.first.arguments as Map)['text'],
      contains('read_beat'),
    );

    await tester.tap(find.byKey(const Key('agent-activity-frame-s1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('agent-frame-preview-image')), findsOneWidget);
    expect(find.textContaining('读取当前分镜 · 0:02'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('agent-frame-preview-image')), findsNothing);

    await tester.tap(find.byKey(const Key('agent-activity-preview-f1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('agent-frame-preview-image')), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
  });

  _testWidgets('运行中的活动条保持折叠并显示实时文本', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: [
            const AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '',
              activityGroup: AgentActivityGroup(
                id: 'g-run',
                summary: '正在生成修改',
                isRunning: true,
                steps: [
                  AgentActivityStep(
                    id: 's1',
                    label: '分析分镜',
                    status: AgentActivityStepStatus.running,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    expect(find.text('运行中'), findsOneWidget);
    expect(find.text('分析分镜'), findsNothing);
    await tester.tap(find.byKey(const Key('agent-activity-g-run')));
    await tester.pump();
    expect(find.text('分析分镜'), findsOneWidget);
  });

  _testWidgets('助手消息使用 AgentMarkdown 渲染粗体与行内代码', (tester) async {
    _setSurface(tester);
    final links = <String>[];
    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: const [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '**重点** 与 `code`',
            ),
          ],
          onLinkTap: (label, url) => links.add('$label:$url'),
        ),
      ),
    );
    expect(find.byType(AgentMarkdown), findsOneWidget);
    final rendered = _renderedText(tester);
    expect(rendered, contains('重点'));
    expect(rendered, contains('code'));
    expect(links, isEmpty);
  });

  _testWidgets('纯系统消息以低调灰字展示且不渲染工具前缀', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: const [
            AgentChatMessageView(
              id: 'sys1',
              role: AgentChatRole.system,
              body: '已恢复工作副本',
            ),
          ],
        ),
      ),
    );
    expect(find.text('已恢复工作副本'), findsOneWidget);
    expect(find.textContaining('工具：'), findsNothing);
  });

  _testWidgets('附件用途升级确认卡显示并可接受/拒绝', (tester) async {
    _setSurface(tester);
    var accepted = 0;
    var rejected = 0;
    await tester.pumpWidget(
      _wrap(
        _panel(
          attachmentUsageActions: AgentAttachmentUsageActions(
            onAccept: () => accepted++,
            onReject: () => rejected++,
          ),
          messages: [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '',
              attachmentUsageProposal: AgentAttachmentUsageProposalView(
                proposalId: 'p1',
                fileName: 'scene.png',
                mimeType: 'image/png',
                thumbnailBytes: _pngBytes,
                targetBeatRef: 'beat:2',
                assetCategory: '场景',
                reason: '需要加入素材库',
              ),
            ),
          ],
        ),
      ),
    );
    expect(find.byType(AttachmentUsageProposalCard), findsOneWidget);
    expect(find.byKey(const Key('agent-usage-proposal-p1')), findsOneWidget);
    expect(find.text('将附件加入作品？'), findsOneWidget);
    expect(find.textContaining('beat:2'), findsOneWidget);

    await _tapVisible(tester, find.byKey(const Key('attachment-usage-accept')));
    expect(accepted, 1);
    await _tapVisible(tester, find.byKey(const Key('attachment-usage-reject')));
    expect(rejected, 1);
  });

  _testWidgets('本轮变更摘要条显示播放/定位/撤回本轮与更多菜单', (tester) async {
    _setSurface(tester);
    var played = 0;
    var locatedChanges = 0;
    var locatedIssue = 0;
    var undoTurn = 0;
    var compared = 0;
    var savedAsNew = 0;
    var restored = 0;

    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: const [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '已完成修改。',
            ),
          ],
          turnSummary: const AgentTurnChangeSummary(
            turnId: 't1',
            patchCount: 2,
            summary: '已修改 2 处：对白与背景',
            statusLabel: '待确认',
            warnings: ['未播放完整片段', '第二处对白缺少说话人'],
            visuallyVerified: true,
            manualReviewNote: '检查第二镜情绪',
          ),
          onPlay: () => played++,
          onLocateChanges: () => locatedChanges++,
          onLocateIssue: () => locatedIssue++,
          onUndoTurn: () => undoTurn++,
          onCompareBeforeAfter: () => compared++,
          onSaveAsNew: () => savedAsNew++,
          onRestoreSnapshot: () => restored++,
        ),
      ),
    );

    expect(find.byKey(const Key('agent-turn-summary')), findsOneWidget);
    expect(find.text('已修改 2 处：对白与背景'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.byKey(const Key('agent-summary-verified')), findsOneWidget);
    expect(find.text('未播放完整片段'), findsOneWidget);
    expect(find.text('第二处对白缺少说话人'), findsNothing);
    await _tapVisible(
      tester,
      find.byKey(const Key('agent-summary-warnings-toggle')),
    );
    expect(find.text('第二处对白缺少说话人'), findsOneWidget);
    expect(find.textContaining('待人工复核：检查第二镜情绪'), findsOneWidget);

    await _tapVisible(tester, find.byKey(const Key('agent-summary-play')));
    expect(played, 1);
    await _tapVisible(tester, find.byKey(const Key('agent-summary-undo-turn')));
    expect(undoTurn, 1);
    expect(find.byKey(const Key('agent-summary-locate')), findsNothing);
    expect(find.byKey(const Key('agent-summary-more')), findsNothing);
    expect(locatedChanges, 0);
    expect(locatedIssue, 0);
    expect(compared, 0);
    expect(savedAsNew, 0);
    expect(restored, 0);

    await _tapVisible(tester, find.byKey(const Key('agent-summary-dismiss')));
    expect(find.byKey(const Key('agent-turn-summary')), findsNothing);
  });

  _testWidgets('旧交付摘要仅保留播放与关闭按钮，且新轮次到来后自动重新显示', (tester) async {
    _setSurface(tester);
    var played = 0;

    await tester.pumpWidget(
      _wrap(
        _panel(
          messages: const [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '已交付。',
            ),
          ],
          deliverySummary: const AgentDeliverySummary(
            versionLabel: 'v3',
            statusLabel: '已完成',
            warnings: ['有一处待复核'],
            visuallyVerified: true,
            manualReviewNote: '人工复核一下',
          ),
          onPlay: () => played++,
          onLocateIssue: () {},
          onMergeToOriginal: () {},
          onDiscardCopy: () {},
          onSaveAsNew: () {},
        ),
      ),
    );

    expect(find.byKey(const Key('agent-turn-summary')), findsOneWidget);
    expect(find.text('交付摘要 · v3'), findsOneWidget);
    expect(find.byKey(const Key('agent-summary-undo-turn')), findsNothing);
    expect(find.byKey(const Key('agent-summary-locate')), findsNothing);
    expect(find.byKey(const Key('agent-summary-more')), findsNothing);

    await _tapVisible(tester, find.byKey(const Key('agent-summary-play')));
    expect(played, 1);
    await _tapVisible(tester, find.byKey(const Key('agent-summary-dismiss')));
    expect(find.byKey(const Key('agent-turn-summary')), findsNothing);

    await tester.pumpWidget(
      _wrap(
        _panel(
          turnSummary: const AgentTurnChangeSummary(
            turnId: 't-next',
            patchCount: 1,
            summary: '下一轮修改',
          ),
          onPlay: () => played++,
        ),
      ),
    );
    expect(find.byKey(const Key('agent-turn-summary')), findsOneWidget);
    expect(find.text('下一轮修改'), findsOneWidget);
  });

  _testWidgets('turnSummary 优先于旧 deliverySummary 展示', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          turnSummary: const AgentTurnChangeSummary(
            turnId: 't1',
            patchCount: 1,
            summary: '新摘要',
          ),
          deliverySummary: const AgentDeliverySummary(
            versionLabel: 'v9',
            statusLabel: '旧状态',
          ),
        ),
      ),
    );
    expect(find.text('新摘要'), findsOneWidget);
    expect(find.textContaining('交付摘要 · v9'), findsNothing);
  });

  _testWidgets('错误横幅显示并可关闭', (tester) async {
    _setSurface(tester);
    var cleared = 0;
    await tester.pumpWidget(
      _wrap(_panel(errorBanner: '连接失败，请重试', onClearError: () => cleared++)),
    );
    expect(find.byKey(const Key('agent-chat-error')), findsOneWidget);
    expect(find.textContaining('连接失败，请重试'), findsOneWidget);
    await tester.tap(find.byKey(const Key('agent-chat-error-clear')));
    await tester.pump();
    expect(cleared, 1);
  });

  _testWidgets('跨版本续聊提示显示并可关闭', (tester) async {
    _setSurface(tester);
    var dismissed = 0;
    await tester.pumpWidget(
      _wrap(
        _panel(
          staleProjectNotice: '作品自上次对话后已有新修改',
          onDismissStaleProjectNotice: () => dismissed++,
        ),
      ),
    );
    expect(
      find.byKey(const Key('agent-chat-stale-project-notice')),
      findsOneWidget,
    );
    expect(find.textContaining('作品自上次对话后已有新修改'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('agent-chat-stale-project-notice-dismiss')),
    );
    await tester.pump();
    expect(dismissed, 1);
  });

  _testWidgets('跨版本续聊提示为空或空白时不渲染', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(_wrap(_panel(staleProjectNotice: '  ')));
    expect(
      find.byKey(const Key('agent-chat-stale-project-notice')),
      findsNothing,
    );
  });

  _testWidgets('320px 窄面板下密集内容 0 溢出', (tester) async {
    _setSurface(tester);
    final image = AgentAttachmentDraft(
      id: 'img',
      fileName: '雨夜场景参考图.png',
      sizeBytes: 204800,
      mimeType: 'image/png',
      thumbnailBytes: _pngBytes,
      bytes: _pngBytes,
    );
    final audio = const AgentAttachmentDraft(
      id: 'aud',
      fileName: 'voice_over_long_name.mp3',
      sizeBytes: 4096,
      mimeType: 'audio/mpeg',
    );
    final text = const AgentAttachmentDraft(
      id: 'txt',
      fileName: '剧本备注很长很长的文件名.txt',
      sizeBytes: 128,
      mimeType: 'text/plain',
    );

    await tester.pumpWidget(
      _wrap(
        _panel(
          showHeader: true,
          isRunning: false,
          statusLabel: '待确认',
          errorBanner: '上一次发送失败：网络连接超时，请检查网络后重试。',
          activeContext: const EditorActiveContext(
            sceneRef: 'scene:very-long-scene-ref',
            beatRef: 'beat:very-long-beat-ref',
            playheadTimeMs: 125000,
            commandRefs: ['cmd:1', 'cmd:2', 'cmd:3'],
          ),
          messages: [
            const AgentChatMessageView(
              id: 'u1',
              role: AgentChatRole.user,
              body: '请把第二镜的对白改得更克制一些，同时保留背景的雨声和远处的雷声。',
              attachments: [
                AgentAttachmentDraft(
                  id: 'ua',
                  fileName: '参考台词.txt',
                  sizeBytes: 2048,
                ),
              ],
            ),
            AgentChatMessageView(
              id: 'a1',
              role: AgentChatRole.assistant,
              body: '已修改 **第二镜对白**，并保留 `rain_loop` 背景音。',
              activityGroup: AgentActivityGroup(
                id: 'g1',
                summary: '读取分镜后完成修改',
                durationMs: 2800,
                hasWarning: true,
                steps: [
                  AgentActivityStep(
                    id: 's1',
                    label: '读取当前分镜',
                    durationMs: 800,
                    detailJson: '{"tool":"read_beat","beat":"b2","ok":true}',
                    frameBytes: _pngBytes,
                    frameTimecode: '0:02',
                  ),
                  const AgentActivityStep(
                    id: 's2',
                    label: '生成修改建议并检查语气',
                    status: AgentActivityStepStatus.warning,
                    durationMs: 2000,
                  ),
                ],
                previewFrames: [
                  (frameId: 'f1', timecode: '0:05', bytes: _pngBytes),
                ],
              ),
            ),
          ],
          draftAttachments: [
            image,
            audio,
            text,
            const AgentAttachmentDraft(
              id: 't4',
              fileName: 'a.txt',
              sizeBytes: 1,
              mimeType: 'text/plain',
            ),
            const AgentAttachmentDraft(
              id: 't5',
              fileName: 'b.txt',
              sizeBytes: 1,
              mimeType: 'text/plain',
            ),
            const AgentAttachmentDraft(
              id: 't6',
              fileName: 'c.txt',
              sizeBytes: 1,
              mimeType: 'text/plain',
            ),
          ],
          turnSummary: const AgentTurnChangeSummary(
            turnId: 't1',
            patchCount: 3,
            summary: '已修改 3 处：第二镜对白、背景雨声参数与角色语气提示。',
            statusLabel: '待确认',
            warnings: ['未播放完整片段，建议播放检查节奏。', '第二处对白缺少说话人标注。'],
            visuallyVerified: true,
            manualReviewNote: '检查第二镜情绪过渡是否自然',
          ),
          onSend: (_, _) {},
          onAddAttachment: () {},
          onRemoveAttachment: (_) {},
          onUpdateAttachmentUsages: (_, _) {},
          onPlay: () {},
          onLocateChanges: () {},
          onUndoTurn: () {},
          onRestoreSnapshot: () {},
          onCompareBeforeAfter: () {},
          onSaveAsNew: () {},
          onMergeToOriginal: () {},
          onDiscardCopy: () {},
          onClearError: () {},
        ),
        width: 320,
        height: 760,
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);

    await _tapVisible(tester, find.byKey(const Key('agent-activity-g1')));
    expect(tester.takeException(), isNull);

    await _tapVisible(
      tester,
      find.byKey(const Key('agent-activity-step-detail-s1')),
    );
    expect(tester.takeException(), isNull);

    await _tapVisible(
      tester,
      find.byKey(const Key('agent-summary-warnings-toggle')),
    );
    expect(tester.takeException(), isNull);
  });

  _testWidgets('900px 宽面板下布局同样 0 溢出', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          showHeader: true,
          activeContext: const EditorActiveContext(
            sceneRef: 's1',
            beatRef: 'b2',
          ),
          messages: const [
            AgentChatMessageView(
              id: 'm1',
              role: AgentChatRole.assistant,
              body: '## 修改说明\n\n- 已调整对白语气\n- 保留背景音',
            ),
          ],
          draftAttachments: [
            AgentAttachmentDraft(
              id: 't1',
              fileName: 'notes.txt',
              sizeBytes: 128,
              mimeType: 'text/plain',
            ),
          ],
          turnSummary: const AgentTurnChangeSummary(
            turnId: 't1',
            patchCount: 2,
            summary: '已修改 2 处',
            statusLabel: '待确认',
          ),
          onPlay: () {},
          onLocateChanges: () {},
          onUndoTurn: () {},
        ),
        width: 900,
        height: 700,
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  _testWidgets('默认不展示上下文芯片，用户消息附件只显示文件名与大小', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        AgentChatPanel(
          workingCopyName: '雨夜副本 v2',
          writableScopeLabel: '场景 1 / 分镜 2-4',
          onStop: () {},
          activeContext: const EditorActiveContext(
            sceneRef: 's1',
            beatRef: 'b2',
            playheadTimeMs: 65000,
            commandRefs: ['cmd:1'],
          ),
          messages: [
            AgentChatMessageView(
              id: 'u1',
              role: AgentChatRole.user,
              body: '看下这两个附件',
              attachments: [
                AgentAttachmentDraft(
                  id: 'internal-img-id',
                  fileName: 'scene.png',
                  sizeBytes: 2048,
                  usages: const {AttachmentUsage.addToProject},
                  mimeType: 'image/png',
                  thumbnailBytes: _pngBytes,
                ),
                const AgentAttachmentDraft(
                  id: 'internal-txt-id',
                  fileName: 'notes.txt',
                  sizeBytes: 128,
                  mimeType: 'text/plain',
                ),
              ],
            ),
          ],
        ),
      ),
    );
    expect(find.byKey(const Key('agent-context-chip')), findsNothing);
    expect(find.text('scene.png'), findsOneWidget);
    expect(find.text('2.0 KB'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('128 B'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('agent-message-attachment-internal-img-id')),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('internal-img-id'), findsNothing);
    expect(find.textContaining('internal-txt-id'), findsNothing);
    expect(find.textContaining('addToProject'), findsNothing);
  });

  _testWidgets('未提供思考强度选项时不渲染切换器', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(_wrap(_panel(onReasoningEffortChanged: (_) {})));
    expect(find.byKey(const Key('agent-chat-reasoning-effort')), findsNothing);
  });

  _testWidgets('思考强度快捷切换触发回调并展示当前值', (tester) async {
    _setSurface(tester);
    final changes = <String>[];
    await tester.pumpWidget(
      _wrap(
        _panel(
          reasoningEfforts: const ['low', 'medium', 'high'],
          reasoningEffort: 'medium',
          onReasoningEffortChanged: changes.add,
        ),
      ),
    );
    expect(
      find.byKey(const Key('agent-chat-reasoning-effort')),
      findsOneWidget,
    );
    expect(find.text('medium'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-chat-reasoning-effort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('high').last);
    await tester.pumpAndSettle();
    expect(changes, ['high']);

    await tester.tap(find.byKey(const Key('agent-chat-reasoning-effort')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自动（不传）'));
    await tester.pumpAndSettle();
    expect(changes, ['high', '']);
  });

  _testWidgets('运行中禁用思考强度切换', (tester) async {
    _setSurface(tester);
    final changes = <String>[];
    await tester.pumpWidget(
      _wrap(
        _panel(
          isRunning: true,
          reasoningEfforts: const ['low', 'high'],
          reasoningEffort: 'low',
          onReasoningEffortChanged: changes.add,
        ),
      ),
    );
    expect(
      find.byKey(const Key('agent-chat-reasoning-effort')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const Key('agent-chat-reasoning-effort')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.text('自动（不传）'), findsNothing);
    expect(changes, isEmpty);
  });

  _testWidgets('工作态展示 ak-ui 工作条与计时，等待确认态不展示工作条', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('working'),
          isRunning: true,
          isWorking: true,
          statusLabel: '正在检查并修改工作副本',
        ),
      ),
    );
    expect(find.byKey(const Key('agent-working-banner')), findsOneWidget);
    expect(find.text('正在检查并修改工作副本'), findsOneWidget);
    expect(find.text('0:00'), findsOneWidget);
    expect(find.byType(AkSpinner), findsOneWidget);
    expect(find.byType(AkScanBar), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    expect(find.text('0:03'), findsOneWidget);

    await tester.pumpWidget(
      _wrap(
        _panel(
          key: const ValueKey('awaiting'),
          isRunning: true,
          isWorking: false,
          statusLabel: '等待确认生图',
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const Key('agent-working-banner')), findsNothing);
    expect(find.byKey(const Key('agent-chat-stop')), findsOneWidget);
  });

  _testWidgets('减少动画与 320px 窄面板下工作态稳定渲染不溢出', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(
      _wrap(
        MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: _panel(
            isRunning: true,
            isWorking: true,
            statusLabel: '正在检查并修改工作副本',
          ),
        ),
        width: 320,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('agent-working-banner')), findsOneWidget);
  });

  _testWidgets('320px 窄面板下思考强度切换器同处一行不溢出', (tester) async {
    _setSurface(tester);
    final drafts = [
      for (var i = 0; i < 5; i++)
        AgentAttachmentDraft(id: 'a$i', fileName: 'file$i.txt', sizeBytes: 128),
    ];
    await tester.pumpWidget(
      _wrap(
        _panel(
          draftAttachments: drafts,
          reasoningEfforts: const ['ultra-high-reasoning', 'high'],
          reasoningEffort: 'ultra-high-reasoning',
          onReasoningEffortChanged: (_) {},
          onSend: (_, _) {},
        ),
        width: 320,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('agent-chat-add-attachment')), findsOneWidget);
    expect(find.byKey(const Key('agent-attachment-count')), findsOneWidget);
    expect(
      find.byKey(const Key('agent-chat-reasoning-effort')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('agent-chat-send')), findsOneWidget);
  });
  _testWidgets('未提供模型切换选项时不渲染模型切换器', (tester) async {
    _setSurface(tester);
    await tester.pumpWidget(_wrap(_panel(onModelSwitchSelected: (_) {})));
    expect(find.byKey(const Key('agent-chat-model-switcher')), findsNothing);
    expect(
      find.byKey(const Key('agent-chat-model-switch-notice')),
      findsNothing,
    );
  });

  _testWidgets('模型切换器展示当前选中项并回调所选模型', (tester) async {
    _setSurface(tester);
    const options = [
      AgentModelSwitchOption(
        value: 'openai:gpt',
        providerId: 'openai',
        providerLabel: 'OpenAI',
        modelId: 'gpt-4.1',
        modelLabel: 'GPT-4.1',
      ),
      AgentModelSwitchOption(
        value: 'anthropic:claude',
        providerId: 'anthropic',
        providerLabel: 'Anthropic',
        modelId: 'claude-sonnet',
        modelLabel: 'Claude Sonnet',
        protocolLabel: 'Anthropic',
        hasApiKey: false,
      ),
    ];
    AgentModelSwitchOption? picked;
    await tester.pumpWidget(
      _wrap(
        _panel(
          modelSwitchOptions: options,
          activeModelSwitchValue: 'openai:gpt',
          onModelSwitchSelected: (option) => picked = option,
        ),
      ),
    );

    expect(find.byKey(const Key('agent-chat-model-switcher')), findsOneWidget);
    expect(find.text('GPT-4.1'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-chat-model-switcher')));
    await tester.pumpAndSettle();
    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('Anthropic'), findsOneWidget);
    expect(find.text('Claude Sonnet（缺密钥）'), findsOneWidget);

    await tester.tap(find.text('Claude Sonnet（缺密钥）'));
    await tester.pumpAndSettle();
    expect(picked?.value, 'anthropic:claude');
    expect(picked?.providerId, 'anthropic');
    expect(picked?.modelId, 'claude-sonnet');
  });

  _testWidgets('模型菜单末尾管理入口只触发 onManageModels', (tester) async {
    _setSurface(tester);
    const options = [
      AgentModelSwitchOption(
        value: 'openai:gpt',
        providerId: 'openai',
        providerLabel: 'OpenAI',
        modelId: 'gpt-4.1',
        modelLabel: 'GPT-4.1',
      ),
    ];
    var managed = 0;
    var switched = 0;
    await tester.pumpWidget(
      _wrap(
        _panel(
          modelSwitchOptions: options,
          activeModelSwitchValue: 'openai:gpt',
          onModelSwitchSelected: (_) => switched++,
          onManageModels: () => managed++,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('agent-chat-model-switcher')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('管理模型配置…'));
    await tester.pumpAndSettle();
    expect(managed, 1);
    expect(switched, 0);
  });

  _testWidgets('运行中禁用模型切换器', (tester) async {
    _setSurface(tester);
    const options = [
      AgentModelSwitchOption(
        value: 'openai:gpt',
        providerId: 'openai',
        providerLabel: 'OpenAI',
        modelId: 'gpt-4.1',
        modelLabel: 'GPT-4.1',
      ),
      AgentModelSwitchOption(
        value: 'anthropic:claude',
        providerId: 'anthropic',
        providerLabel: 'Anthropic',
        modelId: 'claude-sonnet',
        modelLabel: 'Claude Sonnet',
      ),
    ];
    var switched = 0;
    var managed = 0;
    await tester.pumpWidget(
      _wrap(
        _panel(
          isRunning: true,
          modelSwitchOptions: options,
          activeModelSwitchValue: 'openai:gpt',
          onModelSwitchSelected: (_) => switched++,
          onManageModels: () => managed++,
        ),
      ),
    );

    expect(find.byKey(const Key('agent-chat-model-switcher')), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('agent-chat-model-switcher')),
      warnIfMissed: false,
    );
    await tester.pump();
    expect(find.text('管理模型配置…'), findsNothing);
    expect(switched, 0);
    expect(managed, 0);
  });

  _testWidgets('模型切换提示条展示警告文案', (tester) async {
    _setSurface(tester);
    const notice = '当前模型不支持图片理解，已按纯文本模式处理附件。';
    await tester.pumpWidget(_wrap(_panel(modelSwitchNotice: notice)));
    expect(
      find.byKey(const Key('agent-chat-model-switch-notice')),
      findsOneWidget,
    );
    expect(find.text(notice), findsOneWidget);
  });

  _testWidgets('320px 窄面板下模型切换器、附件计数与思考强度同处一行不溢出', (tester) async {
    _setSurface(tester);
    final drafts = [
      for (var i = 0; i < 5; i++)
        AgentAttachmentDraft(id: 'a$i', fileName: 'file$i.txt', sizeBytes: 128),
    ];
    await tester.pumpWidget(
      _wrap(
        _panel(
          draftAttachments: drafts,
          modelSwitchOptions: const [
            AgentModelSwitchOption(
              value: 'provider-long:model-long',
              providerId: 'provider-long',
              providerLabel: '超长供应商名称',
              modelId: 'model-long',
              modelLabel: '超长模型名称用于测试窄屏省略',
            ),
          ],
          activeModelSwitchValue: 'provider-long:model-long',
          onModelSwitchSelected: (_) {},
          onManageModels: () {},
          modelSwitchNotice: '当前模型仅支持纯文本回复，图片附件不会发送给模型。',
          reasoningEfforts: const ['ultra-high-reasoning', 'high'],
          reasoningEffort: 'ultra-high-reasoning',
          onReasoningEffortChanged: (_) {},
          onSend: (_, _) {},
        ),
        width: 320,
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('agent-chat-model-switcher')), findsOneWidget);
    expect(find.byKey(const Key('agent-attachment-count')), findsOneWidget);
    expect(
      find.byKey(const Key('agent-chat-reasoning-effort')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('agent-chat-send')), findsOneWidget);
    expect(
      find.byKey(const Key('agent-chat-model-switch-notice')),
      findsOneWidget,
    );
  });
}

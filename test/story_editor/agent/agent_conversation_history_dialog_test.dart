import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/agent_conversation_history_dialog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    required this.notifier,
    required this.onStartNew,
    required this.onSelect,
    required this.onRename,
    required this.onDelete,
    required this.onClearAll,
    this.nowProvider,
  });

  final ValueNotifier<AgentConversationHistoryViewState> notifier;
  final Future<bool> Function() onStartNew;
  final Future<bool> Function(String conversationId) onSelect;
  final Future<void> Function(String conversationId, String newTitle) onRename;
  final Future<void> Function(String conversationId) onDelete;
  final Future<void> Function() onClearAll;
  final DateTime Function()? nowProvider;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      showAgentConversationHistoryDialog(
        context: context,
        stateListenable: widget.notifier,
        onStartNew: widget.onStartNew,
        onSelect: widget.onSelect,
        onRename: widget.onRename,
        onDelete: widget.onDelete,
        onClearAll: widget.onClearAll,
        nowProvider: widget.nowProvider,
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

Future<ValueNotifier<AgentConversationHistoryViewState>> _openDialog(
  WidgetTester tester, {
  AgentConversationHistoryViewState state =
      const AgentConversationHistoryViewState(),
  Future<bool> Function()? onStartNew,
  Future<bool> Function(String conversationId)? onSelect,
  Future<void> Function(String conversationId, String newTitle)? onRename,
  Future<void> Function(String conversationId)? onDelete,
  Future<void> Function()? onClearAll,
  DateTime Function()? nowProvider,
  Size surface = const Size(1280, 900),
}) async {
  tester.view.physicalSize = surface;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final notifier = ValueNotifier<AgentConversationHistoryViewState>(state);
  addTearDown(notifier.dispose);

  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(light: false),
      builder: (context, inner) => AkControlTheme(
        colors: AkSemantic.dark,
        child: inner ?? const SizedBox.shrink(),
      ),
      home: _Harness(
        key: UniqueKey(),
        notifier: notifier,
        onStartNew: onStartNew ?? () async => true,
        onSelect: onSelect ?? (_) async => true,
        onRename: onRename ?? (_, _) async {},
        onDelete: onDelete ?? (_) async {},
        onClearAll: onClearAll ?? () async {},
        nowProvider: nowProvider,
      ),
    ),
  );
  await tester.pumpAndSettle();
  return notifier;
}

AgentConversationHistoryItem _item(
  String id,
  String title, {
  required DateTime updatedAt,
  int turnCount = 1,
  int messageCount = 2,
  String previewText = '',
  bool hasCompressedHistory = false,
}) {
  return AgentConversationHistoryItem(
    id: id,
    title: title,
    updatedAt: updatedAt,
    turnCount: turnCount,
    messageCount: messageCount,
    previewText: previewText,
    hasCompressedHistory: hasCompressedHistory,
  );
}

void main() {
  testWidgets('空态渲染并保留新建与关闭按钮', (tester) async {
    await _openDialog(tester);

    expect(find.text('历史对话'), findsOneWidget);
    expect(find.text('共 0 条 · 最多保留 50 条'), findsOneWidget);
    expect(find.text('还没有历史对话'), findsOneWidget);
    expect(find.text('发送消息后会自动留存本作品的对话记录，可随时恢复继续对话。'), findsOneWidget);
    expect(find.byKey(const Key('agent-history-clear-all')), findsNothing);
    expect(find.byKey(const Key('agent-history-new')), findsOneWidget);
    expect(find.byKey(const Key('agent-history-close')), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-close')));
    await tester.pumpAndSettle();
    expect(find.text('历史对话'), findsNothing);
  });

  testWidgets('历史列表展示当前/已压缩标签、相对时间与预览', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    final items = [
      _item(
        'c1',
        '雨夜追查',
        updatedAt: now.subtract(const Duration(seconds: 30)),
        turnCount: 3,
        previewText: '雨中对话继续',
        hasCompressedHistory: true,
      ),
      _item(
        'c2',
        '序章',
        updatedAt: now.subtract(const Duration(minutes: 5)),
        turnCount: 1,
      ),
      _item(
        'c3',
        '午后片段',
        updatedAt: now.subtract(const Duration(hours: 3)),
        turnCount: 2,
      ),
      _item('c4', '昨日章节', updatedAt: DateTime(2026, 5, 9, 8, 5)),
      _item('c5', '早春章节', updatedAt: DateTime(2026, 3, 2, 9, 4)),
      _item('c6', '跨年章节', updatedAt: DateTime(2025, 12, 31, 23)),
    ];

    await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: items,
        activeConversationId: 'c1',
        maxConversations: 30,
      ),
      nowProvider: () => now,
    );

    expect(find.text('共 6 条 · 最多保留 30 条'), findsOneWidget);
    expect(find.byKey(const Key('agent-history-item-c1')), findsOneWidget);
    expect(find.byKey(const Key('agent-history-item-c6')), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.text('已压缩'), findsOneWidget);
    expect(find.text('刚刚 · 3 轮'), findsOneWidget);
    expect(find.text('雨中对话继续'), findsOneWidget);
    expect(find.text('5 分钟前 · 1 轮'), findsOneWidget);
    expect(find.text('3 小时前 · 2 轮'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('agent-history-item-c4')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('昨天 08:05 · 1 轮'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('agent-history-item-c5')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('03-02 09:04 · 1 轮'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('agent-history-item-c6')),
      120,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('2025-12-31 · 1 轮'), findsOneWidget);
  });

  testWidgets('点击历史条目回调选中并关闭弹窗', (tester) async {
    final selected = <String>[];
    final notifier = await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [_item('c1', '对话一', updatedAt: DateTime(2026, 5, 10))],
      ),
      onSelect: (id) async {
        selected.add(id);
        return true;
      },
    );
    expect(notifier.value.items.length, 1);

    await tester.tap(find.byKey(const Key('agent-history-item-c1')));
    await tester.pumpAndSettle();

    expect(selected, ['c1']);
    expect(find.text('历史对话'), findsNothing);
  });

  testWidgets('新建对话：返回 true 关闭，返回 false 保持打开', (tester) async {
    var calls = 0;
    var result = false;
    await _openDialog(
      tester,
      onStartNew: () async {
        calls++;
        return result;
      },
    );

    await tester.tap(find.byKey(const Key('agent-history-new')));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('历史对话'), findsOneWidget);

    result = true;
    await tester.tap(find.byKey(const Key('agent-history-new')));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('历史对话'), findsNothing);
  });

  testWidgets('5 条及以上显示搜索栏，支持标题与内容筛选及无命中空态', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    final items = [
      _item('c1', 'Alpha', updatedAt: now, previewText: 'sunny'),
      _item('c2', 'Bravo', updatedAt: now, previewText: 'RAINY weather'),
      _item('c3', 'Charlie', updatedAt: now),
      _item('c4', 'Delta', updatedAt: now),
      _item('c5', 'Echo', updatedAt: now),
    ];

    await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(items: items),
      nowProvider: () => now,
    );

    expect(find.byKey(const Key('agent-history-search')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('agent-history-search')),
      'rain',
    );
    await tester.pump();

    expect(find.byKey(const Key('agent-history-item-c2')), findsOneWidget);
    expect(find.byKey(const Key('agent-history-item-c1')), findsNothing);

    await tester.enterText(
      find.byKey(const Key('agent-history-search')),
      'zzz',
    );
    await tester.pump();

    expect(find.text('没有匹配的对话'), findsOneWidget);
    expect(find.text('尝试更换关键词，或清空搜索条件。'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-search-clear')));
    await tester.pump();

    expect(find.byKey(const Key('agent-history-item-c1')), findsOneWidget);
    expect(find.byKey(const Key('agent-history-item-c5')), findsOneWidget);
    expect(find.text('没有匹配的对话'), findsNothing);
  });

  testWidgets('4 条历史记录不显示搜索栏', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [
          for (var i = 0; i < 4; i++) _item('c$i', '对话 $i', updatedAt: now),
        ],
      ),
      nowProvider: () => now,
    );

    expect(find.byKey(const Key('agent-history-search')), findsNothing);
  });

  testWidgets('重命名流程：空标题禁用确定，确认后回调并刷新列表', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    final renames = <(String, String)>[];
    late ValueNotifier<AgentConversationHistoryViewState> notifier;
    notifier = await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [
          _item('c1', '旧标题', updatedAt: now),
          _item('c2', '另一条', updatedAt: now),
        ],
      ),
      nowProvider: () => now,
      onRename: (id, newTitle) async {
        renames.add((id, newTitle));
        final current = notifier.value;
        notifier.value = AgentConversationHistoryViewState(
          items: [
            for (final item in current.items)
              if (item.id == id)
                AgentConversationHistoryItem(
                  id: item.id,
                  title: newTitle,
                  updatedAt: item.updatedAt,
                  turnCount: item.turnCount,
                  messageCount: item.messageCount,
                  previewText: item.previewText,
                  hasCompressedHistory: item.hasCompressedHistory,
                )
              else
                item,
          ],
          activeConversationId: current.activeConversationId,
          maxConversations: current.maxConversations,
        );
      },
    );

    await tester.tap(find.byKey(const Key('agent-history-menu-c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();

    expect(find.text('重命名对话'), findsOneWidget);
    final input = find.byKey(const Key('agent-history-rename-input'));
    expect(
      tester
          .widget<TextField>(
            find.descendant(of: input, matching: find.byType(TextField)),
          )
          .controller!
          .text,
      '旧标题',
    );

    await tester.enterText(input, '   ');
    await tester.pump();
    expect(
      tester
          .widget<AkButton>(
            find.byKey(const Key('agent-history-rename-confirm')),
          )
          .onPressed,
      isNull,
    );

    await tester.enterText(input, '  新标题  ');
    await tester.pump();
    expect(
      tester
          .widget<AkButton>(
            find.byKey(const Key('agent-history-rename-confirm')),
          )
          .onPressed,
      isNotNull,
    );

    await tester.tap(find.byKey(const Key('agent-history-rename-confirm')));
    await tester.pumpAndSettle();

    expect(renames, [('c1', '新标题')]);
    expect(find.text('重命名对话'), findsNothing);
    expect(find.text('新标题'), findsOneWidget);
    expect(find.text('旧标题'), findsNothing);
  });

  testWidgets('删除单条：取消不删除，确认后回调并刷新列表', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    final deleted = <String>[];
    late ValueNotifier<AgentConversationHistoryViewState> notifier;
    notifier = await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [
          _item('c1', '待删除对话', updatedAt: now),
          _item('c2', '保留对话', updatedAt: now),
        ],
      ),
      nowProvider: () => now,
      onDelete: (id) async {
        deleted.add(id);
        final current = notifier.value;
        notifier.value = AgentConversationHistoryViewState(
          items: current.items.where((item) => item.id != id).toList(),
          activeConversationId: current.activeConversationId == id
              ? null
              : current.activeConversationId,
          maxConversations: current.maxConversations,
        );
      },
    );

    await tester.tap(find.byKey(const Key('agent-history-menu-c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除对话'));
    await tester.pumpAndSettle();

    expect(find.text('删除对话'), findsOneWidget);
    expect(find.text('将删除「待删除对话」的对话记录，不会撤回已写入作品的修改。'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-delete-cancel')));
    await tester.pumpAndSettle();
    expect(deleted, isEmpty);
    expect(find.byKey(const Key('agent-history-item-c1')), findsOneWidget);
    expect(find.text('历史对话'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-menu-c1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除对话'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('agent-history-delete-confirm')));
    await tester.pumpAndSettle();

    expect(deleted, ['c1']);
    expect(notifier.value.items.map((item) => item.id), ['c2']);
    expect(find.byKey(const Key('agent-history-item-c1')), findsNothing);
    expect(find.byKey(const Key('agent-history-item-c2')), findsOneWidget);
  });

  testWidgets('清空全部：取消不处理，确认后回调并回到空态', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    var clearCalls = 0;
    late ValueNotifier<AgentConversationHistoryViewState> notifier;
    notifier = await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [
          _item('c1', '对话一', updatedAt: now),
          _item('c2', '对话二', updatedAt: now),
        ],
      ),
      nowProvider: () => now,
      onClearAll: () async {
        clearCalls++;
        notifier.value = const AgentConversationHistoryViewState();
      },
    );

    await tester.tap(find.byKey(const Key('agent-history-clear-all')));
    await tester.pumpAndSettle();

    expect(find.text('清空全部历史'), findsOneWidget);
    expect(find.text('将删除本作品的全部 2 条历史对话记录，不会撤回已写入作品的修改。'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-clear-cancel')));
    await tester.pumpAndSettle();
    expect(clearCalls, 0);
    expect(find.byKey(const Key('agent-history-item-c1')), findsOneWidget);
    expect(find.text('历史对话'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-history-clear-all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('agent-history-clear-confirm')));
    await tester.pumpAndSettle();

    expect(clearCalls, 1);
    expect(find.text('还没有历史对话'), findsOneWidget);
    expect(find.byKey(const Key('agent-history-clear-all')), findsNothing);
  });

  testWidgets('360x640 窄屏密集内容 0 溢出', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    final items = [
      for (var i = 0; i < 8; i++)
        _item(
          'c$i',
          '非常非常长的历史对话标题用于测试窄屏溢出情况 $i',
          updatedAt: now.subtract(Duration(minutes: i * 7)),
          turnCount: i + 1,
          previewText: '这是一段较长的对话预览文本，用来检查窄屏下的省略与换行表现。',
          hasCompressedHistory: i == 0,
        ),
    ];

    await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: items,
        activeConversationId: 'c0',
      ),
      nowProvider: () => now,
      surface: const Size(360, 640),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('agent-history-search')), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('agent-history-search')),
      'not-found',
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('没有匹配的对话'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('agent-history-search')), '');
    await tester.pump();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('agent-history-menu-c0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重命名'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('重命名对话'), findsOneWidget);
  });

  testWidgets('isBusy 时禁用新建、清空与条目点击', (tester) async {
    final now = DateTime(2026, 5, 10, 12);
    var selected = 0;
    await _openDialog(
      tester,
      state: AgentConversationHistoryViewState(
        items: [_item('c1', '对话一', updatedAt: now)],
        isBusy: true,
      ),
      nowProvider: () => now,
      onSelect: (_) async {
        selected++;
        return true;
      },
    );

    expect(
      tester
          .widget<AkButton>(find.byKey(const Key('agent-history-new')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<AkButton>(find.byKey(const Key('agent-history-clear-all')))
          .onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const Key('agent-history-item-c1')));
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(find.text('历史对话'), findsOneWidget);
  });
}

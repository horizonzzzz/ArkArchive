import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/agent_background_status_bar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

AgentBackgroundBarItem _item({
  required String id,
  String title = '明日方舟',
  AgentBackgroundBarState state = AgentBackgroundBarState.running,
  String statusLabel = '正在离屏试播',
  String conversationTitle = '',
}) => AgentBackgroundBarItem(
  projectId: id,
  projectTitle: title,
  state: state,
  statusLabel: statusLabel,
  conversationTitle: conversationTitle,
);

Widget _host({
  required List<AgentBackgroundBarItem> items,
  required void Function(String) onReturn,
  required void Function(String) onStop,
  required void Function(String) onDismiss,
  bool bottomSafeArea = false,
}) => MaterialApp(
  theme: buildAppTheme(light: false),
  builder: (context, inner) => AkControlTheme(
    colors: AkSemantic.dark,
    child: inner ?? const SizedBox.shrink(),
  ),
  home: Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: AgentBackgroundStatusBar(
        items: items,
        onReturnToProject: onReturn,
        onStopProject: onStop,
        onDismissItem: onDismiss,
        bottomSafeArea: bottomSafeArea,
      ),
    ),
  ),
);

void main() {
  testWidgets('items 为空时不渲染状态条', (tester) async {
    await tester.pumpWidget(
      _host(
        items: const [],
        onReturn: (_) {},
        onStop: (_) {},
        onDismiss: (_) {},
      ),
    );
    expect(find.byKey(const Key('agent-background-status-bar')), findsNothing);
  });

  testWidgets('running 状态渲染文案并回调返回与停止', (tester) async {
    final returned = <String>[];
    final stopped = <String>[];
    await tester.pumpWidget(
      _host(
        items: [_item(id: 'p1')],
        onReturn: returned.add,
        onStop: stopped.add,
        onDismiss: (_) {},
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('《明日方舟》'), findsOneWidget);
    expect(find.text('正在离屏试播'), findsOneWidget);
    expect(find.byKey(const Key('agent-bg-toggle-expand')), findsNothing);

    await tester.tap(find.byKey(const Key('agent-bg-return-p1')));
    await tester.pump();
    expect(returned, ['p1']);

    await tester.tap(find.byKey(const Key('agent-bg-stop-p1')));
    await tester.pump();
    expect(stopped, ['p1']);
  });

  testWidgets('awaitingConfirm 状态显示去确认主按钮并回调', (tester) async {
    final returned = <String>[];
    final stopped = <String>[];
    await tester.pumpWidget(
      _host(
        items: [
          _item(
            id: 'p2',
            state: AgentBackgroundBarState.awaitingConfirm,
            statusLabel: '等待确认生图',
            conversationTitle: '立绘生成',
          ),
        ],
        onReturn: returned.add,
        onStop: stopped.add,
        onDismiss: (_) {},
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('等待确认生图 · 立绘生成'), findsOneWidget);
    expect(find.text('去确认'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-bg-return-p2')));
    await tester.pump();
    expect(returned, ['p2']);

    await tester.tap(find.byKey(const Key('agent-bg-stop-p2')));
    await tester.pump();
    expect(stopped, ['p2']);
  });

  testWidgets('completed 状态显示关闭按钮而非停止按钮', (tester) async {
    final dismissed = <String>[];
    final stopped = <String>[];
    await tester.pumpWidget(
      _host(
        items: [
          _item(
            id: 'p3',
            state: AgentBackgroundBarState.completed,
            statusLabel: '已完成',
          ),
        ],
        onReturn: (_) {},
        onStop: stopped.add,
        onDismiss: dismissed.add,
      ),
    );
    await tester.pump();

    expect(find.text('返回'), findsOneWidget);
    expect(find.byKey(const Key('agent-bg-stop-p3')), findsNothing);
    expect(find.byKey(const Key('agent-bg-dismiss-p3')), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-bg-dismiss-p3')));
    await tester.pump();
    expect(dismissed, ['p3']);
    expect(stopped, isEmpty);
  });

  testWidgets('failed 状态显示关闭按钮并回调关闭', (tester) async {
    final dismissed = <String>[];
    await tester.pumpWidget(
      _host(
        items: [
          _item(
            id: 'p4',
            state: AgentBackgroundBarState.failed,
            statusLabel: '运行失败',
          ),
        ],
        onReturn: (_) {},
        onStop: (_) {},
        onDismiss: dismissed.add,
      ),
    );
    await tester.pump();

    expect(find.text('运行失败'), findsOneWidget);
    expect(find.byKey(const Key('agent-bg-stop-p4')), findsNothing);
    await tester.tap(find.byKey(const Key('agent-bg-dismiss-p4')));
    await tester.pump();
    expect(dismissed, ['p4']);
  });

  testWidgets('多任务可展开并操作其余项，减至一项自动收起', (tester) async {
    final returned = <String>[];
    final stopped = <String>[];
    final dismissed = <String>[];
    final items = [
      _item(id: 'p1'),
      _item(
        id: 'p2',
        title: '采购中心',
        state: AgentBackgroundBarState.awaitingConfirm,
        statusLabel: '等待确认生图',
      ),
      _item(
        id: 'p3',
        title: '剧情关卡',
        state: AgentBackgroundBarState.failed,
        statusLabel: '运行失败',
      ),
    ];
    Widget build(List<AgentBackgroundBarItem> list) => _host(
      items: list,
      onReturn: returned.add,
      onStop: stopped.add,
      onDismiss: dismissed.add,
    );

    await tester.pumpWidget(build(items));
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('共 3 项'), findsOneWidget);
    expect(find.byKey(const Key('agent-bg-return-p2')), findsNothing);
    expect(find.byKey(const Key('agent-bg-return-p3')), findsNothing);

    await tester.tap(find.byKey(const Key('agent-bg-toggle-expand')));
    await tester.pump();

    expect(find.byKey(const Key('agent-bg-return-p2')), findsOneWidget);
    expect(find.byKey(const Key('agent-bg-return-p3')), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent-bg-return-p2')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('agent-bg-stop-p2')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('agent-bg-return-p3')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('agent-bg-dismiss-p3')));
    await tester.pump();

    expect(returned, ['p2', 'p3']);
    expect(stopped, ['p2']);
    expect(dismissed, ['p3']);

    await tester.pumpWidget(build([items.first]));
    await tester.pump();

    expect(find.byKey(const Key('agent-bg-toggle-expand')), findsNothing);
    expect(find.byKey(const Key('agent-bg-return-p2')), findsNothing);
    expect(find.byKey(const Key('agent-bg-return-p3')), findsNothing);
  });

  testWidgets('360x640 窄屏渲染无 overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _host(
        items: [
          _item(
            id: 'p1',
            title: '一个非常非常长的泰拉大陆行动档案作品标题用于验证窄屏省略',
            statusLabel: '正在离屏试播一个非常非常长的状态描述用于验证窄屏省略',
            conversationTitle: '很长的会话标题',
          ),
          _item(
            id: 'p2',
            title: '另一个同样很长的作品标题用于验证展开列表窄屏',
            state: AgentBackgroundBarState.awaitingConfirm,
            statusLabel: '等待确认生图',
          ),
          _item(
            id: 'p3',
            title: '第三个很长的作品标题',
            state: AgentBackgroundBarState.failed,
            statusLabel: '运行失败',
          ),
        ],
        onReturn: (_) {},
        onStop: (_) {},
        onDismiss: (_) {},
        bottomSafeArea: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('agent-bg-toggle-expand')));
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}

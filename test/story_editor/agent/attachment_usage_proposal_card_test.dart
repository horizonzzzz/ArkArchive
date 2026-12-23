import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/attachment_usage_proposal_card.dart';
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

void main() {
  testWidgets('待确认态展示附件信息与拟变更说明，仅显示拒绝/接受两个主按钮', (tester) async {
    var accept = 0;
    var reject = 0;
    await tester.pumpWidget(
      _wrap(
        AttachmentUsageProposalCard(
          fileName: '立绘参考.png',
          mimeType: 'image/png',
          thumbnailBytes: Uint8List.fromList([1, 2, 3]),
          targetBeatRef: 'scene:1/beat:2',
          assetCategory: '角色立绘',
          reason: '检测到你希望把该附件用于当前分镜。',
          statusLabel: '已处理',
          onAccept: () => accept++,
          onReject: () => reject++,
        ),
      ),
    );

    expect(find.text('将附件加入作品？'), findsOneWidget);
    expect(find.text('立绘参考.png'), findsOneWidget);
    expect(find.text('image/png'), findsOneWidget);
    expect(find.text('目标分镜：scene:1/beat:2'), findsOneWidget);
    expect(find.text('角色立绘'), findsOneWidget);
    expect(
      find.text('当前仅用于『理解参考』，接受后将切换为『加入作品』并导入素材库'),
      findsOneWidget,
    );
    expect(find.text('检测到你希望把该附件用于当前分镜。'), findsOneWidget);
    expect(find.text('已处理'), findsNothing);

    expect(
      find.byKey(const Key('attachment-usage-accept')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('attachment-usage-reject')),
      findsOneWidget,
    );
    expect(find.text('接受'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);

    await tester.tap(find.byKey(const Key('attachment-usage-accept')));
    await tester.tap(find.byKey(const Key('attachment-usage-reject')));
    await tester.pump();
    expect(accept, 1);
    expect(reject, 1);
  });

  testWidgets('非待确认态显示状态提示条且不显示操作按钮', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AttachmentUsageProposalCard(
          fileName: '参考图.jpg',
          mimeType: 'image/jpeg',
          isPending: false,
          statusLabel: '已切换为「加入作品」',
        ),
      ),
    );

    expect(find.text('已切换为「加入作品」'), findsOneWidget);
    expect(find.byKey(const Key('attachment-usage-accept')), findsNothing);
    expect(find.byKey(const Key('attachment-usage-reject')), findsNothing);
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
  });

  testWidgets('缩略图字节损坏时回退到占位图标', (tester) async {
    await tester.pumpWidget(
      _wrap(
        AttachmentUsageProposalCard(
          fileName: 'broken.png',
          mimeType: 'image/png',
          thumbnailBytes: Uint8List.fromList([1, 2, 3, 4]),
        ),
      ),
    );
    await tester.pump();
    expect(find.byIcon(Icons.insert_drive_file_outlined), findsOneWidget);
  });
}

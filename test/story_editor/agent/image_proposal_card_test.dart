import 'dart:typed_data';

import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/image_proposal_card.dart';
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

ImageReferenceInput _ref(String id) => ImageReferenceInput(
  sourceType: ImageReferenceSource.userAttachment,
  refId: id,
  label: '$id.png',
  role: 'character_face',
  width: 512,
  height: 512,
  sha256: 'abcdef0123456789abcdef0123456789',
  mimeType: 'image/png',
);

ImageProposal _proposal({
  ImageProposalStatus status = ImageProposalStatus.pending,
  ImageGenMode mode = ImageGenMode.edits,
  List<ImageReferenceInput>? references,
  String prompt = '一个站在雨中的少女立绘',
}) {
  return ImageProposal(
    proposalId: 'p1',
    sessionId: 's1',
    projectRevision: 3,
    configVersion: 1,
    targetBeatRef: 'scene:1/beat:2',
    usage: ImageUsageKind.character,
    prompt: prompt,
    size: '1024x1024',
    count: 2,
    quality: 'standard',
    transparentRequested: true,
    transparentFallbackNote: '当前模型不支持透明背景，将生成纯色背景。',
    mode: mode,
    references: references ?? [_ref('ref-1'), _ref('ref-2')],
    serviceBaseUrl: 'https://api.example.com/v1',
    serviceDomain: 'api.example.com',
    modelId: 'img-model-1',
    estimatedCostNote: '费用未知，服务商可能收费',
    confirmationFingerprint: 'fp-1',
    createdAt: DateTime.utc(2026, 1, 1),
    expiresAt: DateTime.utc(2026, 1, 1, 0, 10),
    status: status,
  );
}

GeneratedImage _image() => GeneratedImage(
  bytes: Uint8List.fromList([1, 2, 3, 4]),
  sha256: 'deadbeefdeadbeef',
  mimeType: 'image/png',
);

void main() {
  testWidgets('展示参考图清单与 /images/edits 模式及费用提示', (tester) async {
    await tester.pumpWidget(_wrap(ImageProposalCard(proposal: _proposal())));
    await tester.pump();

    expect(find.textContaining('/images/edits'), findsWidgets);
    expect(find.text('ref-1.png'), findsOneWidget);
    expect(find.text('ref-2.png'), findsOneWidget);
    expect(find.text('用户文件'), findsNWidgets(2));
    expect(find.textContaining('512 × 512'), findsNWidgets(2));
    expect(find.textContaining('角色：character_face'), findsNWidgets(2));
    expect(find.textContaining('费用未知，服务商可能收费'), findsOneWidget);
    expect(find.textContaining('api.example.com'), findsWidgets);
    expect(find.textContaining('img-model-1'), findsOneWidget);
    expect(find.textContaining('1024x1024'), findsOneWidget);
    expect(find.textContaining('当前模型不支持透明背景'), findsOneWidget);
    expect(find.text('确认生成 2 张'), findsOneWidget);
  });

  testWidgets('编辑提示词与删除参考图触发回调', (tester) async {
    String? updatedPrompt;
    int? updatedCount;
    String? removedRef;
    var addRef = 0;

    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(),
          onUpdateProposal: ({prompt, count, size}) {
            updatedPrompt = prompt;
            updatedCount = count;
          },
          onAddReference: () => addRef++,
          onRemoveReference: (id) => removedRef = id,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('image-proposal-edit')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('image-proposal-prompt-input')),
        matching: find.byType(EditableText),
      ),
      '新的提示词内容',
    );
    await tester.tap(find.byKey(const Key('image-proposal-save-edit')));
    await tester.pumpAndSettle();
    expect(updatedPrompt, '新的提示词内容');
    expect(updatedCount, 2);

    await tester.tap(find.byKey(const Key('image-proposal-edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('image-proposal-remove-ref-ref-1')));
    await tester.tap(find.byKey(const Key('image-proposal-add-reference')));
    await tester.pump();
    expect(removedRef, 'ref-1');
    expect(addRef, 1);
  });

  testWidgets('待确认状态展示 5 个主操作并触发；双击确认只提交一次', (tester) async {
    var confirm = 0;
    var textOnly = 0;
    var existing = 0;
    var skip = 0;

    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(),
          onConfirm: () => confirm++,
          onTextOnly: () => textOnly++,
          onUseExistingAsset: () => existing++,
          onSkip: () => skip++,
        ),
      ),
    );

    expect(find.byKey(const Key('image-proposal-edit')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-confirm')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-text-only')), findsOneWidget);
    expect(
      find.byKey(const Key('image-proposal-existing-asset')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('image-proposal-skip')), findsOneWidget);

    // 双击确认：提交锁保证只触发一次。
    await tester.tap(find.byKey(const Key('image-proposal-confirm')));
    await tester.tap(find.byKey(const Key('image-proposal-confirm')));
    await tester.pump();
    expect(confirm, 1);

    await tester.tap(find.byKey(const Key('image-proposal-text-only')));
    await tester.tap(find.byKey(const Key('image-proposal-existing-asset')));
    await tester.tap(find.byKey(const Key('image-proposal-skip')));
    await tester.pump();
    expect(textOnly, 1);
    expect(existing, 1);
    expect(skip, 1);
  });

  testWidgets('无参考图时不显示仅用文字生成', (tester) async {
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(
            mode: ImageGenMode.generations,
            references: const [],
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('image-proposal-text-only')), findsNothing);
    expect(find.textContaining('/images/generations'), findsWidgets);
  });

  testWidgets('inFlight 状态禁止重复提交并显示取消', (tester) async {
    var cancel = 0;
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(status: ImageProposalStatus.inFlight),
          onCancel: () => cancel++,
        ),
      ),
    );

    expect(find.byKey(const Key('image-proposal-confirm')), findsNothing);
    expect(find.byType(AkSpinner), findsOneWidget);
    final cancelFinder = find.byKey(
      const Key('image-proposal-cancel-inflight'),
    );
    expect(cancelFinder, findsOneWidget);
    await tester.tap(cancelFinder);
    await tester.pump();
    expect(cancel, 1);
  });

  testWidgets('failed 展示脱敏错误与重新编辑', (tester) async {
    var reEdit = 0;
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(status: ImageProposalStatus.failed),
          failure: const ImageGenFailure(
            errorCode: 'http_401',
            sanitizedMessage: '鉴权失败，请检查 API Key。',
            category: ImageGenFailureCategory.auth,
            statusCode: 401,
          ),
          onReEdit: () => reEdit++,
        ),
      ),
    );
    expect(find.textContaining('鉴权失败，请检查 API Key。'), findsOneWidget);
    expect(find.textContaining('401'), findsOneWidget);
    await tester.tap(find.byKey(const Key('image-proposal-reedit')));
    await tester.pump();
    expect(reEdit, 1);
    expect(find.byKey(const Key('image-proposal-prompt-input')), findsOneWidget);
  });

  testWidgets('downloadFailed 仅提供重试下载与放弃，不提供重新生成', (tester) async {
    var retry = 0;
    var abandon = 0;
    var regenerate = 0;
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(status: ImageProposalStatus.downloadFailed),
          downloadHost: 'cdn.example.com',
          failure: const ImageGenFailure(
            errorCode: 'http_502',
            sanitizedMessage: '下载生成结果失败',
            category: ImageGenFailureCategory.network,
            statusCode: 502,
          ),
          onRetryDownload: () => retry++,
          onAbandon: () => abandon++,
          onRegenerate: () => regenerate++,
        ),
      ),
    );
    expect(find.textContaining('cdn.example.com'), findsOneWidget);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-retry-download')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-abandon')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-regenerate')), findsNothing);
    expect(find.byKey(const Key('image-proposal-confirm')), findsNothing);

    await tester.tap(find.byKey(const Key('image-proposal-retry-download')));
    await tester.tap(find.byKey(const Key('image-proposal-abandon')));
    await tester.pump();
    expect(retry, 1);
    expect(abandon, 1);
    expect(regenerate, 0);
  });

  testWidgets('unknownBilling 醒目标注结果未知可能已计费且不提供自动重发', (tester) async {
    var abandon = 0;
    var regenerate = 0;
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(status: ImageProposalStatus.unknownBilling),
          onAbandon: () => abandon++,
          onRegenerate: () => regenerate++,
        ),
      ),
    );
    expect(find.textContaining('结果未知，可能已计费'), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-confirm')), findsNothing);
    expect(find.byKey(const Key('image-proposal-regenerate')), findsNothing);
    await tester.tap(find.byKey(const Key('image-proposal-abandon')));
    await tester.pump();
    expect(abandon, 1);
    expect(regenerate, 0);
  });

  testWidgets('completed 支持用于此镜、确认后重新生成与丢弃', (tester) async {
    tester.view.physicalSize = const Size(1280, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var apply = 0;
    var regenerate = 0;
    var discard = 0;
    final image = _image();
    await tester.pumpWidget(
      _wrap(
        ImageProposalCard(
          proposal: _proposal(status: ImageProposalStatus.completed),
          images: [image],
          onApplyToBeat: (_) => apply++,
          onRegenerate: () => regenerate++,
          onDiscard: () => discard++,
        ),
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.byKey(const Key('image-proposal-apply')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('image-proposal-apply')));
    await tester.pump();
    expect(apply, 1);

    // 重新生成必须先经过二次确认。
    await tester.tap(find.byKey(const Key('image-proposal-regenerate')));
    await tester.pumpAndSettle();
    expect(find.byType(AkDialog), findsOneWidget);
    expect(regenerate, 0);
    await tester.tap(
      find.descendant(
        of: find.byType(AkDialog),
        matching: find.text('确认重新生成'),
      ),
    );
    await tester.pumpAndSettle();
    expect(regenerate, 1);

    await tester.tap(find.byKey(const Key('image-proposal-discard')));
    await tester.pump();
    expect(discard, 1);
  });
}

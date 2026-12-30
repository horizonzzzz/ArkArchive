import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/attachment_usage_proposal_card.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/agent/image_proposal_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'agent_ui_test_helpers.dart';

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
  testWidgets('展示参考图、模式与费用信息；待确认态仅接受/拒绝并可展开编辑；无参考图仍仅接受/拒绝', (tester) async {
    await tester.pumpWidget(
      wrapAgentWidget(ImageProposalCard(proposal: _proposal())),
    );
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

    String? updatedPrompt;
    int? updatedCount;
    String? removedRef;
    var addRef = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('pending'),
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
    expect(find.byKey(const Key('image-proposal-confirm')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-skip')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-edit')), findsOneWidget);
    expect(find.text('接受'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-text-only')), findsNothing);
    expect(
      find.byKey(const Key('image-proposal-existing-asset')),
      findsNothing,
    );
    expect(find.byKey(const Key('image-proposal-prompt-input')), findsNothing);

    await tapKey(tester, 'image-proposal-edit');
    expect(
      find.byKey(const Key('image-proposal-prompt-input')),
      findsOneWidget,
    );
    await tester.enterText(
      find.descendant(
        of: find.byKey(const Key('image-proposal-prompt-input')),
        matching: find.byType(EditableText),
      ),
      '新的提示词内容',
    );
    await tapKey(tester, 'image-proposal-save-edit');
    expect(updatedPrompt, '新的提示词内容');
    expect(updatedCount, 2);

    await tapKey(tester, 'image-proposal-edit');
    await tester.tap(find.byKey(const Key('image-proposal-remove-ref-ref-1')));
    await tester.tap(find.byKey(const Key('image-proposal-add-reference')));
    await tester.pump();
    expect(removedRef, 'ref-1');
    expect(addRef, 1);

    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('no-refs'),
          proposal: _proposal(
            mode: ImageGenMode.generations,
            references: const [],
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('image-proposal-text-only')), findsNothing);
    expect(find.byKey(const Key('image-proposal-confirm')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-skip')), findsOneWidget);
    expect(find.textContaining('/images/generations'), findsWidgets);
  });

  testWidgets('双击接受只触发一次；待确认卡片收到失败结果后解除提交锁', (tester) async {
    var confirm = 0;
    var skip = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          proposal: _proposal(),
          onConfirm: () => confirm++,
          onSkip: () => skip++,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('image-proposal-confirm')));
    await tester.tap(find.byKey(const Key('image-proposal-confirm')));
    await tester.pump();
    expect(confirm, 1);
    await tester.tap(find.byKey(const Key('image-proposal-skip')));
    await tester.pump();
    expect(skip, 1);

    var unlockConfirm = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('unlock'),
          proposal: _proposal(),
          onConfirm: () => unlockConfirm++,
        ),
      ),
    );
    await tester.pump();
    final confirmFinder = find.byKey(const Key('image-proposal-confirm'));
    await tester.tap(confirmFinder);
    await tester.pump();
    expect(unlockConfirm, 1);
    expect(tester.widget<AkButton>(confirmFinder).loading, isTrue);

    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('unlock'),
          proposal: _proposal(),
          failure: const ImageGenFailure(
            errorCode: 'missing_api_key',
            sanitizedMessage: '尚未配置生图 API Key。',
            category: ImageGenFailureCategory.auth,
          ),
          onConfirm: () => unlockConfirm++,
        ),
      ),
    );
    await tester.pump();
    expect(find.textContaining('尚未配置生图 API Key'), findsOneWidget);
    final unlocked = tester.widget<AkButton>(confirmFinder);
    expect(unlocked.loading, isFalse);
    expect(unlocked.onPressed, isNotNull);
  });

  testWidgets('inFlight 状态禁止重复提交并显示取消', (tester) async {
    var cancel = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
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
      wrapAgentWidget(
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
    expect(
      find.byKey(const Key('image-proposal-prompt-input')),
      findsOneWidget,
    );
  });

  testWidgets('downloadFailed 仅提供重试下载与放弃；重试锁定按钮，失败信息更新后解锁', (tester) async {
    var retry = 0;
    var abandon = 0;
    var regenerate = 0;
    Widget build(ImageGenFailure failure) => wrapAgentWidget(
      ImageProposalCard(
        proposal: _proposal(status: ImageProposalStatus.downloadFailed),
        downloadHost: 'cdn.example.com',
        failure: failure,
        onRetryDownload: () => retry++,
        onAbandon: () => abandon++,
        onRegenerate: () => regenerate++,
      ),
    );
    const failure502 = ImageGenFailure(
      errorCode: 'http_502',
      sanitizedMessage: '下载生成结果失败',
      category: ImageGenFailureCategory.network,
      statusCode: 502,
    );
    await tester.pumpWidget(build(failure502));
    expect(find.textContaining('cdn.example.com'), findsOneWidget);
    expect(find.textContaining('HTTP 502'), findsOneWidget);
    final retryFinder = find.byKey(const Key('image-proposal-retry-download'));
    expect(retryFinder, findsOneWidget);
    expect(find.byKey(const Key('image-proposal-abandon')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-regenerate')), findsNothing);
    expect(find.byKey(const Key('image-proposal-confirm')), findsNothing);

    await tester.ensureVisible(retryFinder);
    await tester.pump();
    await tester.tap(find.byKey(const Key('image-proposal-abandon')));
    await tester.pump();
    await tester.tap(retryFinder);
    await tester.pump();
    expect(retry, 1);
    expect(abandon, 1);
    final locked = tester.widget<AkButton>(retryFinder);
    expect(locked.loading, isTrue);
    expect(locked.onPressed, isNull);
    await tester.tap(retryFinder, warnIfMissed: false);
    await tester.pump();
    expect(retry, 1);

    await tester.pumpWidget(
      build(
        const ImageGenFailure(
          errorCode: 'http_503',
          sanitizedMessage: '下载生成结果失败',
          category: ImageGenFailureCategory.network,
          statusCode: 503,
        ),
      ),
    );
    await tester.pump();
    final unlocked = tester.widget<AkButton>(retryFinder);
    expect(unlocked.loading, isFalse);
    expect(unlocked.onPressed, isNotNull);
    expect(regenerate, 0);
  });

  testWidgets('unknownBilling 醒目标注结果未知可能已计费且不提供自动重发', (tester) async {
    var abandon = 0;
    var regenerate = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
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

  testWidgets('completed 只显示接受/拒绝，重新生成需二次确认，纯色底显示边缘去底入口', (tester) async {
    setTestSurface(tester, size: const Size(1280, 1800));
    var apply = 0;
    var regenerate = 0;
    var discard = 0;
    final image = _image();
    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('completed'),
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

    expect(find.byKey(const Key('image-proposal-apply')), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-discard')), findsOneWidget);
    expect(find.text('接受'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
    expect(find.byKey(const Key('image-proposal-confirm')), findsNothing);
    expect(find.byKey(const Key('image-proposal-skip')), findsNothing);

    await tester.tap(find.byKey(const Key('image-proposal-apply')));
    await tester.pump();
    expect(apply, 1);

    await tapKey(tester, 'image-proposal-regenerate');
    expect(find.byType(AkDialog), findsOneWidget);
    expect(regenerate, 0);
    final dialog = find.byType(AkDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('拒绝')),
      findsOneWidget,
    );
    await tester.tap(find.descendant(of: dialog, matching: find.text('接受')));
    await tester.pumpAndSettle();
    expect(regenerate, 1);

    await tester.tap(find.byKey(const Key('image-proposal-discard')));
    await tester.pump();
    expect(discard, 1);

    final bytes = await tester.runAsync(
      () => buildSolidPng(const Color(0xFFFF0000)),
    );
    expect(bytes, isNotNull);
    await tester.pumpWidget(
      wrapAgentWidget(
        ImageProposalCard(
          key: const ValueKey('solid'),
          proposal: _proposal(status: ImageProposalStatus.completed),
          images: [
            GeneratedImage(
              bytes: bytes!,
              sha256: 'solid-red',
              mimeType: 'image/png',
            ),
          ],
          onApplyToBeat: (_) {},
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();
    expect(find.text('边缘去底'), findsOneWidget);
    expect(
      find.byKey(const Key('image-proposal-matting-solid-red')),
      findsOneWidget,
    );
  });

  testWidgets('cancelled/rejected/expired 终态卡片提供关闭按钮并触发 onDiscard', (
    tester,
  ) async {
    for (final status in [
      ImageProposalStatus.cancelled,
      ImageProposalStatus.rejected,
      ImageProposalStatus.expired,
    ]) {
      var discarded = 0;
      await tester.pumpWidget(
        wrapAgentWidget(
          ImageProposalCard(
            key: ValueKey(status),
            proposal: _proposal(status: status),
            onDiscard: () => discarded++,
          ),
        ),
      );
      await tester.pump();
      final close = find.byKey(const Key('image-proposal-close'));
      expect(close, findsOneWidget);
      await tester.ensureVisible(close);
      await tester.tap(close);
      await tester.pump();
      expect(discarded, 1);
    }
  });

  testWidgets('附件用途升级确认卡：待确认态操作、非待确认态状态条与坏缩略图回退', (tester) async {
    var accept = 0;
    var reject = 0;
    await tester.pumpWidget(
      wrapAgentWidget(
        AttachmentUsageProposalCard(
          fileName: '立绘参考.png',
          mimeType: 'image/png',
          thumbnailBytes: kTinyPngBytes,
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
    expect(find.text('当前仅用于『理解参考』，接受后将切换为『加入作品』并导入素材库'), findsOneWidget);
    expect(find.text('检测到你希望把该附件用于当前分镜。'), findsOneWidget);
    expect(find.text('已处理'), findsNothing);
    expect(find.byKey(const Key('attachment-usage-accept')), findsOneWidget);
    expect(find.byKey(const Key('attachment-usage-reject')), findsOneWidget);
    expect(find.text('接受'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);

    await tester.tap(find.byKey(const Key('attachment-usage-accept')));
    await tester.tap(find.byKey(const Key('attachment-usage-reject')));
    await tester.pump();
    expect(accept, 1);
    expect(reject, 1);

    await tester.pumpWidget(
      wrapAgentWidget(
        const AttachmentUsageProposalCard(
          key: ValueKey('done'),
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

    await tester.pumpWidget(
      wrapAgentWidget(
        AttachmentUsageProposalCard(
          key: const ValueKey('broken'),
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

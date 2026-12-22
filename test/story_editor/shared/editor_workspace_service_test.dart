import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_helpers.dart';

void main() {
  group('EditorWorkspaceService 会话、接管、幂等与撤销', () {
    test('单写多读、dryRun 不改版本、REVISION_CONFLICT、requestId 幂等与冲突', () async {
      final base = sampleProject();
      final repo = FakeWorkspaceRepository([base]);
      final store = MemoryAgentSessionStore();
      final ws = await EditorWorkspaceService.open(
        project: base,
        sessionStore: store,
        repository: repo,
      );

      final r1 = ws.openSession(ownerKind: EditorSessionOwnerKind.mcp);
      final r2 = ws.openSession(ownerKind: EditorSessionOwnerKind.builtinAgent);
      expect(r1.canWrite, isFalse);
      expect(r2.canWrite, isFalse);

      final w1 = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      expect(w1.canWrite, isTrue);

      // 不能同时打开第二个写会话
      expect(
        () => ws.openSession(
          ownerKind: EditorSessionOwnerKind.mcp,
          permission: const SessionPermission.readWrite(),
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.permissionDenied,
          ),
        ),
      );

      // dryRun 不推进版本
      final dry = await ws.applyPatch(
        sessionId: w1.id,
        leaseToken: w1.leaseToken!,
        baseRevision: 0,
        dryRun: true,
        operations: [
          {
            'op': 'update_args',
            'commandRef': 'c2',
            'args': {'time': '0.5'},
          },
        ],
      );
      expect(dry.dryRun, isTrue);
      expect(ws.revision, 0);

      // 正式提交推进版本
      final ops = [
        {
          'op': 'insert_commands',
          'beatRef': 'b2',
          'before': 'c3',
          'commands': [
            {'tag': 'dialog', 'args': <String, String>{}},
            {'tag': 'stopmusic', 'args': {'fadetime': '0.2'}},
          ],
        },
      ];
      final applied = await ws.applyPatch(
        sessionId: w1.id,
        leaseToken: w1.leaseToken!,
        baseRevision: 0,
        requestId: 'edit-001',
        operations: ops,
      );
      expect(applied.applied, isTrue);
      expect(applied.revision, 1);
      expect(ws.revision, 1);

      // 同一 requestId + 相同内容 -> 幂等重放，不再重复插入
      final replayed = await ws.applyPatch(
        sessionId: w1.id,
        leaseToken: w1.leaseToken!,
        baseRevision: 0,
        requestId: 'edit-001',
        operations: ops,
      );
      expect(replayed.replayed, isTrue);
      expect(ws.revision, 1);
      expect(ws.project.scenes[0].beats[1].commands.length, 3);

      // 同一 requestId + 不同内容 -> REQUEST_ID_CONFLICT
      await expectLater(
        ws.applyPatch(
          sessionId: w1.id,
          leaseToken: w1.leaseToken!,
          baseRevision: 1,
          requestId: 'edit-001',
          operations: [
            {'op': 'set_metadata', 'title': '不同内容'},
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.requestIdConflict,
          ),
        ),
      );

      // 版本过期 -> REVISION_CONFLICT
      await expectLater(
        ws.applyPatch(
          sessionId: w1.id,
          leaseToken: w1.leaseToken!,
          baseRevision: 0,
          requestId: 'edit-002',
          operations: [
            {'op': 'set_metadata', 'title': '过期写'},
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.revisionConflict,
          ),
        ),
      );
    });

    test('接管后即使版本未变，旧写者迟到请求也返回 SESSION_REVOKED；MCP 撤销不能越权撤其他会话', () async {
      final base = sampleProject();
      final ws = await EditorWorkspaceService.open(
        project: base,
        sessionStore: MemoryAgentSessionStore(),
        repository: FakeWorkspaceRepository([base]),
      );

      final mcp = ws.openSession(
        ownerKind: EditorSessionOwnerKind.mcp,
        permission: const SessionPermission.readWrite(),
      );
      final oldLease = mcp.leaseToken!;

      // 用户手动接管，且未做任何修改（revision 仍为 0）
      final manual = ws.takeover(ownerKind: EditorSessionOwnerKind.manual);
      expect(ws.revision, 0);
      expect(mcp.canWrite, isFalse);

      // 旧 MCP 会话以相同 revision=0 尝试写入 -> 必须拒绝 SESSION_REVOKED
      await expectLater(
        ws.applyPatch(
          sessionId: mcp.id,
          leaseToken: oldLease,
          baseRevision: 0,
          operations: [
            {'op': 'set_metadata', 'title': '迟到写'},
          ],
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.sessionRevoked,
          ),
        ),
      );

      // 手动会话提交一批修改（revision -> 1）
      await ws.applyPatch(
        sessionId: manual.id,
        leaseToken: manual.leaseToken!,
        baseRevision: 0,
        operations: [
          {'op': 'set_metadata', 'title': '用户手动改名'},
        ],
      );
      expect(ws.revision, 1);

      // 新 MCP 会话接管后尝试 restrictToSession=true 撤销 -> 不得撤销用户手动批次
      final mcp2 = ws.takeover(ownerKind: EditorSessionOwnerKind.mcp);
      await expectLater(
        ws.undoLastBatch(sessionId: mcp2.id, restrictToSession: true),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.invalidOperation,
          ),
        ),
      );

      // 新 MCP 提交自己的批次后，只能撤销自己的那一批，且推进版本
      await ws.applyPatch(
        sessionId: mcp2.id,
        leaseToken: mcp2.leaseToken!,
        baseRevision: 1,
        requestId: 'mcp-edit-1',
        operations: [
          {'op': 'set_metadata', 'title': 'MCP 改名'},
        ],
      );
      expect(ws.revision, 2);
      expect(ws.project.title, 'MCP 改名');

      final undone = await ws.undoLastBatch(
        sessionId: mcp2.id,
        expectedBaseRevision: 2,
        restrictToSession: true,
      );
      expect(undone.revision, 3);
      expect(ws.project.title, '用户手动改名');
    });
  });

  group('storyRead、assetImport、storyValidate 与交付合并', () {
    test('storyRead 四视图（outline/detail/source/diff）与 activeContext 快照', () async {
      final base = sampleProject();
      final ws = await EditorWorkspaceService.open(
        project: base,
        sessionStore: MemoryAgentSessionStore(),
      );
      ws.activeContext = const EditorActiveContext(
        sceneRef: 's1',
        beatRef: 'b1',
        commandRefs: ['c1'],
        playheadTimeMs: 420,
      );

      final outline = await ws.storyRead(view: 'outline');
      expect(outline.items.length, 2);
      expect(outline.activeContext?['beatRef'], 'b1');
      expect(outline.activeContext?['playheadTimeMs'], 420);

      final detail = await ws.storyRead(view: 'detail', ref: 'b2');
      expect(detail.items, isNotEmpty);

      final source = await ws.storyRead(view: 'source');
      expect(source.source, isNotNull);
      expect(source.lineMap, isNotEmpty);

      final w = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      await ws.applyPatch(
        sessionId: w.id,
        leaseToken: w.leaseToken!,
        baseRevision: 0,
        operations: [
          {
            'op': 'update_args',
            'commandRef': 'c1',
            'args': {'text': '修改后的对白。'},
          },
        ],
      );
      final diff = await ws.storyRead(view: 'diff', compareRevision: 0);
      expect(diff.compareRevision, 0);
      expect(diff.items, isNotEmpty);

      final validation = await ws.storyValidate();
      expect(validation.revision, 1);
      expect(validation.sizes['withinAssetLimit'], isTrue);
    });

    test('assetImport 魔数与尺寸校验、暂存隔离及授权边界', () async {
      final base = sampleProject();
      final ws = await EditorWorkspaceService.open(
        project: base,
        sessionStore: MemoryAgentSessionStore(),
        attachments: [
          EditorAttachment(
            ref: 'att1',
            name: 'station.png',
            bytes: pngBytes(1280, 720),
            purpose: 'adopt',
            mediaType: 'background',
          ),
        ],
      );
      final w = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(
          allowedAttachmentRefs: {'att1'},
        ),
      );

      // 合法附件导入暂存，暂未写入 project.assets
      final imported = await ws.assetImport(
        sessionId: w.id,
        leaseToken: w.leaseToken!,
        attachmentRef: 'att1',
      );
      expect(imported.assetKey, startsWith('local_'));
      expect(ws.stagedAssets.containsKey(imported.assetKey), isTrue);
      expect(ws.project.assets.containsKey(imported.assetKey), isFalse);

      // 伪造扩展名但魔数非法 -> UNSUPPORTED_ASSET
      await expectLater(
        ws.assetImport(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
          bytes: Uint8List.fromList([1, 2, 3, 4, 5]),
          name: 'fake.png',
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.unsupportedAsset,
          ),
        ),
      );

      // 超过 8192 像素 -> UNSUPPORTED_ASSET
      await expectLater(
        ws.assetImport(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
          bytes: pngBytes(9000, 100),
          name: 'huge.png',
        ),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.unsupportedAsset,
          ),
        ),
      );
    });

    test('交付：合并回原作品保留 ID/derivedFrom/回退快照；外部改动或软删除阻止静默覆盖；支持另存为新作品', () async {
      final tempDir = await Directory.systemTemp.createTemp('ark_ws_merge_');
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final store = FileAgentSessionStore(tempDir);
      final original = sampleProject(title: '原始作品').copyWith(
        derivedFrom: 'main_01_01',
      );
      final repo = FakeWorkspaceRepository([original]);

      final ws = await EditorWorkspaceService.open(
        project: original,
        sessionStore: store,
        repository: repo,
      );
      final w = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      await ws.applyPatch(
        sessionId: w.id,
        leaseToken: w.leaseToken!,
        baseRevision: 0,
        operations: [
          {
            'op': 'update_args',
            'commandRef': 'c1',
            'args': {'text': '精修对白。'},
          },
        ],
      );

      // 1. 原作品被外部改动 -> 阻止静默覆盖 ORIGINAL_MODIFIED
      repo.projects[original.id] = original.copyWith(title: '外部改过的标题');
      await expectLater(
        ws.mergeBackToOriginal(sessionId: w.id, leaseToken: w.leaseToken!),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.originalModified,
          ),
        ),
      );

      // 2. 原作品被软删除 -> 阻止覆盖 ORIGINAL_DELETED
      repo.projects[original.id] = original.copyWith(deletedAt: DateTime.now());
      await expectLater(
        ws.mergeBackToOriginal(sessionId: w.id, leaseToken: w.leaseToken!),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.originalDeleted,
          ),
        ),
      );

      // 3. 另存为新作品：不受原作品变动影响，生成新 ID
      final savedCopy = await ws.saveAsNewProject(
        sessionId: w.id,
        leaseToken: w.leaseToken!,
        title: '另存新作品',
      );
      expect(savedCopy.id, isNot(original.id));
      expect(savedCopy.title, '另存新作品');
      expect(savedCopy.scenes[0].beats[0].commands[0].args['text'], '精修对白。');

      // 4. 恢复原作品未变状态 -> 成功合并、保留 ID 与 derivedFrom、生成回退快照
      repo.projects[original.id] = original;
      final merged = await ws.mergeBackToOriginal(
        sessionId: w.id,
        leaseToken: w.leaseToken!,
      );
      expect(merged.project.id, original.id);
      expect(merged.project.derivedFrom, 'main_01_01');
      expect(
        repo.projects[original.id]!.scenes[0].beats[0].commands[0].args['text'],
        '精修对白。',
      );
      final temps = await store.listTemp(original.id);
      expect(temps.any((name) => name.startsWith('rollback_')), isTrue);
    });
  });
}

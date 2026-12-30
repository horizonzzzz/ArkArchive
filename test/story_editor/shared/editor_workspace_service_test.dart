import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_paths.dart';
import 'package:arknights_story_player/story_editor/preview_runner/audio_feature_extractor.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

import 'test_helpers.dart';

MediaCatalog _sampleCatalog() => MediaCatalog(
  variables: const {
    'bgm1': 'sound_beta_2/music/test',
    'sfx1': 'sound_beta_2/sound/test',
  },
  characters: const {
    'char_002_amiya': {
      'size': {'x': 100, 'y': 100},
      'pos': {'x': 0, 'y': 0},
      'array': [
        {'image': 'char/0', 'body': 0, 'index': 0, 'alias': ''},
      ],
    },
  },
  backgroundPpu: const {'bg_corridor': {}},
);

EditorMaterialIndex _sampleMaterialIndex() => EditorMaterialIndex(
  data: const EditorMaterialIndexData(
    backgrounds: {'bg_offline': MaterialMetadata(label: '离线背景')},
    cgs: {'cg_test': MaterialMetadata(label: '测试 CG', scriptCount: 2)},
  ),
);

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
            {
              'tag': 'stopmusic',
              'args': {'fadetime': '0.2'},
            },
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

      // 新 MCP 会话接管后尝试 restrictToSession=true 撤销 -> 不得越过用户手动批次
      final mcp2 = ws.takeover(ownerKind: EditorSessionOwnerKind.mcp);
      await expectLater(
        ws.undoLastBatch(sessionId: mcp2.id, restrictToSession: true),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.revisionConflict,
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
      expect(ws.batches.last.isUndo, isTrue);

      // 禁止连续两次 undo 变成 redo
      await expectLater(
        ws.undoLastBatch(sessionId: mcp2.id, restrictToSession: false),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.invalidOperation,
          ),
        ),
      );

      // 提交新批次后，若中间插入外部手改（syncExternalProject 推进 revision），禁止越过手改撤销
      await ws.applyPatch(
        sessionId: mcp2.id,
        leaseToken: mcp2.leaseToken!,
        baseRevision: 3,
        operations: [
          {'op': 'set_metadata', 'title': 'MCP 第二次改名'},
        ],
      );
      expect(ws.revision, 4);
      ws.syncExternalProject(ws.project.copyWith(title: '外部手改标题'));
      expect(ws.revision, 5);
      await expectLater(
        ws.undoLastBatch(sessionId: mcp2.id, restrictToSession: true),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.revisionConflict,
          ),
        ),
      );
      await expectLater(
        ws.undoLastBatch(sessionId: mcp2.id, restrictToSession: false),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.revisionConflict,
          ),
        ),
      );
    });

    test('undoLastBatch 在无批次时返回 invalidOperation，允许非限定模式撤销最新其他会话批次', () async {
      final ws = await EditorWorkspaceService.open(
        project: sampleProject(title: '初始标题'),
        sessionStore: MemoryAgentSessionStore(),
      );
      final s1 = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      await expectLater(
        ws.undoLastBatch(sessionId: s1.id),
        throwsA(
          isA<EditorToolError>().having(
            (e) => e.code,
            'code',
            EditorToolError.invalidOperation,
          ),
        ),
      );

      await ws.applyPatch(
        sessionId: s1.id,
        leaseToken: s1.leaseToken!,
        baseRevision: 0,
        operations: [
          {'op': 'set_metadata', 'title': '会话一修改'},
        ],
      );
      final s2 = ws.takeover(ownerKind: EditorSessionOwnerKind.mcp);
      final undone = await ws.undoLastBatch(
        sessionId: s2.id,
        restrictToSession: false,
      );
      expect(undone.revision, 2);
      expect(ws.project.title, '初始标题');
    });
  });

  group('storyRead、assetImport、storyValidate 与交付合并', () {
    test(
      'storyRead 四视图（outline/detail/source/diff）、activeContext、diff 可用版本提示与音乐继承',
      () async {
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

        {
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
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
              {'op': 'set_metadata', 'title': '版本一'},
            ],
          );
          await expectLater(
            ws.storyRead(view: 'diff', compareRevision: 9),
            throwsA(
              isA<EditorToolError>()
                  .having((e) => e.message, 'message', contains('版本 9'))
                  .having((e) => e.message, 'message', contains('可用版本：0, 1')),
            ),
          );
        }

        {
          final project = EditorProject(
            id: 'a' * 32,
            title: '音乐继承',
            scenes: [
              EditorScene('第一幕', [
                StoryBeat('起', [
                  const EditCommand('playmusic', {'key': 'bgm_main'}),
                ]),
                StoryBeat('承', [
                  const EditCommand('delay', {'time': '1'}),
                ]),
              ]),
            ],
          );
          final ws = await EditorWorkspaceService.open(
            project: project,
            sessionStore: MemoryAgentSessionStore(),
          );
          final detail = await ws.storyRead(view: 'detail');
          final music = detail.inherited
              .map((row) => (row['inherited'] as Map)['music'])
              .whereType<Map>()
              .firstOrNull;
          expect(music?['value'], 'bgm_main');
          expect(music?['fromBeatRef'], 'b1');
        }
      },
    );

    test('助手按实时配额检查暂存、直接挂载和替换，同一素材只占一份', () async {
      final first = pngBytes(32, 32);
      final second = pngBytes(64, 64);
      var limit = first.length;
      final ws = await EditorWorkspaceService.open(
        project: sampleProject(),
        sessionStore: MemoryAgentSessionStore(),
        assetLimitProvider: () => limit,
      );
      final session = ws.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      Future<AssetImportResult> stage(Uint8List bytes) => ws.assetImport(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
        bytes: bytes,
        name: 'bg.png',
      );
      Future<PatchOutcome> apply(Map<String, Object?> op) => ws.applyPatch(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
        baseRevision: ws.revision,
        operations: [op],
      );
      final over = throwsA(
        isA<EditorToolError>().having(
          (e) => e.code,
          'code',
          EditorToolError.quotaExceeded,
        ),
      );
      final staged = await stage(first);
      final sizes = (await ws.storyValidate()).sizes;
      expect(sizes['stagedBytes'], first.length);
      expect(sizes['assetBytes'], first.length);
      await expectLater(stage(second), over);
      final direct = {
        'op': 'attach_asset',
        'name': 'b.png',
        'base64': base64Encode(second),
      };
      await expectLater(apply(direct), over);
      expect(ws.revision, 0);
      await apply({
        'op': 'attach_asset',
        'name': 'a.png',
        'key': staged.assetKey,
      });
      expect(ws.stagedAssets, isEmpty);
      expect(ws.project.assetBytes, first.length);
      limit--;
      expect((await ws.storyValidate()).sizes['withinProjectLimit'], isFalse);
      await expectLater(
        apply({...direct, 'op': 'replace_asset', 'oldKey': staged.assetKey}),
        over,
      );
      limit = first.length + second.length;
      await apply(direct);
      await apply(direct);
      expect(ws.project.assetBytes, limit);
      expect((await ws.storyValidate()).sizes['withinProjectLimit'], isTrue);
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
      final original = sampleProject(title: '原始作品')
          .copyWith(derivedFrom: 'main_01_01');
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

    test('removePendingCandidate 移除全部匹配项并持久化，未知 id 返回 false', () async {
      final store = MemoryAgentSessionStore();
      final ws = await EditorWorkspaceService.open(
        project: sampleProject(),
        sessionStore: store,
      );
      await ws.addPendingCandidate(
        const PendingCandidate(id: 'cand_1', kind: 'image_proposal'),
      );
      await ws.addPendingCandidate(
        const PendingCandidate(id: 'cand_1', kind: 'image_proposal'),
      );
      await ws.addPendingCandidate(
        const PendingCandidate(id: 'cand_2', kind: 'rewrite_proposal'),
      );

      expect(await ws.removePendingCandidate('cand_1'), isTrue);
      expect(ws.pendingCandidates.map((item) => item.id), ['cand_2']);
      final persisted = await store.read(ws.projectId);
      expect(persisted.pendingCandidates.map((item) => item.id), ['cand_2']);

      expect(await ws.removePendingCandidate('missing'), isFalse);
      expect(ws.pendingCandidates.map((item) => item.id), ['cand_2']);
      final unchanged = await store.read(ws.projectId);
      expect(unchanged.pendingCandidates.map((item) => item.id), ['cand_2']);
    });
  });

  group('素材检索 V2：类型过滤、分页、官方目录与实时同步', () {
    test('assetSearch 本地来源过滤、分页与多词相关度排序', () async {
        final tempDir = await Directory.systemTemp.createTemp('ark_ws_assets_');
        addTearDown(() async {
          if (await tempDir.exists()) await tempDir.delete(recursive: true);
        });
        await File('${tempDir.path}${Platform.pathSeparator}bg_dir.png')
            .writeAsBytes(pngBytes(16, 16));
        await File('${tempDir.path}${Platform.pathSeparator}sfx.ogg')
            .writeAsBytes(Uint8List.fromList([1, 2, 3, 4]));

        final png = EditorAsset.create(
          'bg_project.png',
          pngBytes(64, 32),
          width: 64,
          height: 32,
        );
        final base = sampleProject().copyWith(assets: {png.key: png});
        final ws = await EditorWorkspaceService.open(
          project: base,
          sessionStore: MemoryAgentSessionStore(),
          attachments: [
            EditorAttachment(
              ref: 'att1',
              name: 'att.png',
              bytes: pngBytes(32, 32),
              mediaType: 'image/png',
            ),
          ],
        );
        final w = ws.openSession(
          ownerKind: EditorSessionOwnerKind.builtinAgent,
          permission: SessionPermission.readWrite(
            allowedAttachmentRefs: const {'att1'},
            allowedImportDirs: {tempDir.path},
          ),
        );
        await ws.assetImport(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
          bytes: mp3Bytes(),
          name: 'theme.mp3',
        );

        final all = await ws.assetSearch(
          sessionId: w.id,
          includeMaterials: false,
        );
        expect(all.totalCount, 5);
        expect(all.nextCursor, isNull);
        expect(all.items.take(3).map((item) => item.source), [
          'project',
          'staged',
          'attachment',
        ]);
        expect(
          all.items.skip(3).every((item) => item.source == 'importDir'),
          isTrue,
        );

        final images = await ws.assetSearch(
          sessionId: w.id,
          type: 'image',
          includeMaterials: false,
        );
        expect(images.items.length, 3);
        expect(images.items.every((item) => item.kind == 'image'), isTrue);

        final backgrounds = await ws.assetSearch(
          sessionId: w.id,
          type: 'background',
          includeMaterials: false,
        );
        expect(backgrounds.items.length, 3);
        expect(backgrounds.items.every((item) => item.kind == 'image'), isTrue);

        final music = await ws.assetSearch(
          sessionId: w.id,
          type: 'music',
          includeMaterials: false,
        );
        expect(music.items.length, 2);
        expect(music.items.every((item) => item.kind == 'audio'), isTrue);

        final page1 = await ws.assetSearch(
          sessionId: w.id,
          includeMaterials: false,
          limit: 2,
        );
        expect(page1.items.length, 2);
        expect(page1.totalCount, 5);
        expect(page1.nextCursor, 2);

        final page2 = await ws.assetSearch(
          sessionId: w.id,
          includeMaterials: false,
          cursor: 2,
          limit: 2,
        );
        expect(page2.items.length, 2);
        expect(page2.nextCursor, 4);

        final page3 = await ws.assetSearch(
          sessionId: w.id,
          includeMaterials: false,
          cursor: 4,
          limit: 2,
        );
        expect(page3.items.length, 1);
        expect(page3.nextCursor, isNull);

        {
          final catalog = MediaCatalog(
            variables: const {},
            characters: const {},
            backgroundPpu: const {
              'bg_exact': 1,
              'bg_all_primary': 1,
              'bg_all_mixed': 1,
              'bg_two_hits': 1,
              'bg_one_name': 1,
              'bg_one_alias': 1,
              'bg_unrelated': 1,
            },
          );
          final index = EditorMaterialIndex(
            data: const EditorMaterialIndexData(
              backgrounds: {
                'bg_exact': MaterialMetadata(label: '雨夜 天台 城市', scriptCount: 1),
                'bg_all_primary': MaterialMetadata(label: '城市天台雨夜', scriptCount: 1),
                'bg_all_mixed': MaterialMetadata(
                  label: '雨夜天台',
                  aliases: ['城市'],
                  scriptCount: 1,
                ),
                'bg_two_hits': MaterialMetadata(label: '雨夜天台走廊', scriptCount: 1),
                'bg_one_name': MaterialMetadata(label: '城市街道', scriptCount: 1),
                'bg_one_alias': MaterialMetadata(
                  label: '港湾夜景',
                  aliases: ['雨夜'],
                  scriptCount: 1,
                ),
                'bg_unrelated': MaterialMetadata(label: '洁白走廊', scriptCount: 1),
              },
            ),
          );
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
            materialIndex: index,
            catalog: catalog,
          );

          final result = await ws.assetSearch(
            keyword: '雨夜 天台 城市',
            type: 'background',
          );
          expect(result.items, isNotEmpty);
          expect(result.items.map((item) => item.key).toList(), [
            'bg_exact',
            'bg_all_primary',
            'bg_all_mixed',
            'bg_two_hits',
            'bg_one_name',
            'bg_one_alias',
          ]);

          final byPunctuation = await ws.assetSearch(
            keyword: '雨夜、城市',
            type: 'background',
          );
          expect(
            byPunctuation.items.take(3).map((item) => item.key),
            containsAll(['bg_exact', 'bg_all_primary', 'bg_all_mixed']),
          );
        }
    });

    test('assetSearch 官方目录优先级、离线语义元数据与分类筛选', () async {
        final catalog = _sampleCatalog();
        final index = _sampleMaterialIndex();
        final png = EditorAsset.create(
          'local_bg.png',
          pngBytes(32, 32),
          width: 32,
          height: 32,
        );
        final ws = await EditorWorkspaceService.open(
          project: sampleProject().copyWith(assets: {png.key: png}),
          sessionStore: MemoryAgentSessionStore(),
          materialIndex: index,
          catalog: catalog,
        );

        final all = await ws.assetSearch();
        expect(all.totalCount, 7);
        expect(all.items.map((item) => item.key), [
          png.key,
          'bg_corridor',
          'char_002_amiya',
          'cg_test',
          r'$bgm1',
          r'$sfx1',
          'bg_offline',
        ]);
        expect(all.items[0].source, 'project');
        expect(all.items[1].status, 'online');
        expect(all.items[1].kind, 'image');
        expect(all.items[2].status, 'online');
        expect(all.items[2].kind, 'character');
        expect(all.items[3].status, 'online');
        expect(all.items[4].status, 'online');
        expect(all.items[4].kind, 'audio');
        expect(all.items[4].uri, isNotNull);
        expect(all.items[6].status, 'unavailable');

        final backgrounds = await ws.assetSearch(type: 'background');
        expect(backgrounds.items.map((item) => item.key), [
          png.key,
          'bg_corridor',
          'bg_offline',
        ]);

        final characters = await ws.assetSearch(type: 'character');
        expect(characters.items.last.key, 'char_002_amiya');

        final cg = await ws.assetSearch(type: 'cg');
        final cgItem = cg.items.firstWhere((item) => item.source == 'official');
        expect(cgItem.name, 'cg test');
        expect(cgItem.semanticLabel, '测试 CG');

        final music = await ws.assetSearch(type: 'music');
        expect(music.items.single.key, r'$bgm1');

        final sound = await ws.assetSearch(type: 'sound');
        expect(sound.items.single.key, r'$sfx1');

        final audio = await ws.assetSearch(type: 'audio');
        expect(audio.items.length, 2);
        expect(audio.items.every((item) => item.kind == 'audio'), isTrue);

        final images = await ws.assetSearch(type: 'image');
        expect(images.items.length, 5);

        final byKeyword = await ws.assetSearch(keyword: 'amiya');
        expect(byKeyword.items.single.key, 'char_002_amiya');

        final localOnly = await ws.assetSearch(includeMaterials: false);
        expect(localOnly.items.single.key, png.key);

        final firstPage = await ws.assetSearch(type: 'image', limit: 2);
        expect(firstPage.totalCount, 5);
        expect(firstPage.items.length, 2);
        expect(firstPage.nextCursor, 2);
        final secondPage = await ws.assetSearch(
          type: 'image',
          cursor: 2,
          limit: 3,
        );
        expect(secondPage.items.length, 3);
        expect(secondPage.nextCursor, isNull);

        {
          final index = EditorMaterialIndex(
            data: const EditorMaterialIndexData(
              backgrounds: {
                'bg_room_study': MaterialMetadata(
                  category: '室内·建筑',
                  summary: '一间木制书房',
                  tags: ['室内', '书房'],
                  scriptCount: 12,
                ),
                'bg_room_hall': MaterialMetadata(
                  category: '室内·建筑',
                  summary: '大厅',
                  tags: ['大厅'],
                  scriptCount: 4,
                ),
                'bg_forest_camp': MaterialMetadata(
                  category: '自然·野外',
                  summary: '森林营地',
                  tags: ['野外'],
                  scriptCount: 30,
                ),
              },
              cgs: {
                'cg_amiya': MaterialMetadata(
                  label: '阿米娅的微笑',
                  category: '人物特写',
                  summary: '阿米娅在甲板微笑',
                  tags: ['阿米娅', '微笑'],
                  scriptCount: 7,
                ),
              },
            ),
          );
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
            materialIndex: index,
            catalog: MediaCatalog(variables: {}, characters: {}, backgroundPpu: {}),
          );

          final all = await ws.assetSearch();
          expect(all.categories['室内·建筑'], 2);
          expect(all.categories['自然·野外'], 1);
          expect(all.categories['人物特写'], 1);

          final study = all.items.firstWhere((item) => item.key == 'bg_room_study');
          expect(study.category, '室内·建筑');
          expect(study.summary, '一间木制书房');
          expect(study.tags, ['室内', '书房']);
          expect(study.scriptCount, 12);

          final cg = all.items.firstWhere((item) => item.key == 'cg_amiya');
          expect(cg.category, '人物特写');
          expect(cg.semanticLabel, '阿米娅的微笑');
          expect(cg.name, isNot('阿米娅的微笑'));
          expect(cg.summary, '阿米娅在甲板微笑');
          expect(cg.tags, ['阿米娅', '微笑']);
          expect(cg.scriptCount, 7);

          final exact = await ws.assetSearch(category: '自然·野外');
          expect(exact.items.map((item) => item.key), ['bg_forest_camp']);
          expect(exact.categories.keys, contains('室内·建筑'));

          final partial = await ws.assetSearch(category: '室内');
          expect(partial.totalCount, 2);
          expect(partial.items.map((item) => item.key).toSet(), {
            'bg_room_study',
            'bg_room_hall',
          });

          final byKeyword = await ws.assetSearch(keyword: '书房');
          expect(byKeyword.items.single.key, 'bg_room_study');
          expect(byKeyword.categories, {'室内·建筑': 1});
        }
    });

    test('assetSearch 未命中提示：上位词检索建议与 includeMaterials 引导', () async {
        final ws = await EditorWorkspaceService.open(
          project: sampleProject(),
          sessionStore: MemoryAgentSessionStore(),
        );
        final result = await ws.assetSearch(keyword: '甲板', type: 'background');
        expect(result.items, isEmpty);
        expect(result.note, contains('未命中关键词「甲板」'));
        expect(result.note, contains('上位场景词'));

        {
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
          );
          final result = await ws.assetSearch(
            type: 'music',
            includeMaterials: false,
          );
          expect(result.items, isEmpty);
          expect(result.note, contains('includeMaterials=true'));
          expect(result.note, contains('online'));
        }
    });

    test('syncExternalProject 同步外部编辑并保持合并校验一致，可清空历史快照', () async {
        final base = sampleProject();
        final repo = FakeWorkspaceRepository([base]);
        final ws = await EditorWorkspaceService.open(
          project: base,
          sessionStore: MemoryAgentSessionStore(),
          repository: repo,
        );
        final w = ws.openSession(
          ownerKind: EditorSessionOwnerKind.builtinAgent,
          permission: const SessionPermission.readWrite(),
        );

        final edited = ws.project.copyWith(title: '手动编辑标题');
        repo.projects[base.id] = edited;
        expect(ws.syncExternalProject(edited), 1);
        expect(ws.revision, 1);
        expect(ws.project.title, '手动编辑标题');

        final structural = ws.project.copyWith(
          scenes: [
            EditorScene('新幕', [
              StoryBeat('新镜', [
                const EditCommand('delay', {'time': '1'}),
              ]),
            ]),
          ],
        );
        repo.projects[base.id] = structural;
        expect(ws.syncExternalProject(structural, bumpRevision: false), 1);
        final detail = await ws.storyRead(view: 'detail', ref: 'b1');
        expect(detail.items, isNotEmpty);

        // 外部编辑同步后，助手基于新基线提交并合并回原作品不再误报冲突
        await ws.applyPatch(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
          baseRevision: 1,
          operations: [
            {
              'op': 'update_args',
              'commandRef': 'c1',
              'args': {'time': '3'},
            },
          ],
        );
        final merged = await ws.mergeBackToOriginal(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
        );
        expect(merged.project.scenes[0].beats[0].commands[0].args['time'], '3');

        {
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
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
              {'op': 'set_metadata', 'title': '版本一'},
            ],
          );
          await ws.applyPatch(
            sessionId: w.id,
            leaseToken: w.leaseToken!,
            baseRevision: 1,
            operations: [
              {'op': 'set_metadata', 'title': '版本二'},
            ],
          );
          expect(ws.revision, 2);
          ws.syncExternalProject(
            ws.project,
            bumpRevision: false,
            invalidateSnapshots: true,
          );
          expect(ws.revision, 2);
          await expectLater(
            ws.storyRead(view: 'diff', compareRevision: 0),
            throwsA(
              isA<EditorToolError>().having(
                (e) => e.code,
                'code',
                EditorToolError.invalidOperation,
              ),
            ),
          );
          final current = await ws.storyRead(view: 'diff', compareRevision: 2);
          expect(current.items, isEmpty);
        }
    });

    test('重开工作区以传入作品为准，拒绝旧工作副本并忽略存量旧 workingProjectJson', () async {
        final base = sampleProject();
        final repo = FakeWorkspaceRepository([base]);
        final store = MemoryAgentSessionStore();
        final ws = await EditorWorkspaceService.open(
          project: base,
          sessionStore: store,
          repository: repo,
        );
        final w = ws.openSession(
          ownerKind: EditorSessionOwnerKind.builtinAgent,
          permission: const SessionPermission.readWrite(),
        );
        final patched = await ws.applyPatch(
          sessionId: w.id,
          leaseToken: w.leaseToken!,
          baseRevision: 0,
          operations: [
            {
              'op': 'update_args',
              'commandRef': 'c2',
              'args': {'time': '9'},
            },
          ],
        );
        expect(patched.applied, isTrue);

        // 模拟用户手动修改/撤回：恢复原延迟并新增指令，使旧引用表形状失配。
        final manual = base.copyWith(
          title: '手改后的标题',
          scenes: [
            base.scenes.first,
            EditorScene('第二幕', [
              StoryBeat('道别', [
                ...base.scenes[1].beats.first.commands,
                const EditCommand('delay', {'time': '1.5'}),
              ]),
            ]),
          ],
        );
        ws.syncExternalProject(manual, bumpRevision: true);

        // 重新打开必须采用传入的最新手改作品，不能恢复旧 workingProjectJson。
        final reopened = await EditorWorkspaceService.open(
          project: manual,
          sessionStore: store,
          repository: repo,
        );
        expect(reopened.project.title, '手改后的标题');
        expect(reopened.project.scenes[0].beats[0].commands[1].args['time'], '2');
        expect(
          reopened.project.scenes[1].beats[0].commands[1].args['time'],
          '1.5',
        );
        expect(reopened.refs.matches(reopened.project), isTrue);

        final w2 = reopened.openSession(
          ownerKind: EditorSessionOwnerKind.builtinAgent,
          permission: const SessionPermission.readWrite(),
        );
        final next = await reopened.applyPatch(
          sessionId: w2.id,
          leaseToken: w2.leaseToken!,
          baseRevision: reopened.revision,
          operations: [
            {
              'op': 'update_args',
              'commandRef': 'c2',
              'args': {'time': '7'},
            },
          ],
        );
        expect(next.applied, isTrue);
        expect(reopened.project.title, '手改后的标题');
        expect(reopened.project.scenes[0].beats[0].commands[1].args['time'], '7');
        expect(
          reopened.project.scenes[1].beats[0].commands[1].args['time'],
          '1.5',
        );

        {
          final manual = sampleProject(title: '手动修改后的标题').copyWith(
            scenes: [
              EditorScene('手动幕', [
                StoryBeat('手动分镜', [
                  const EditCommand('dialogue', {
                    'name': '阿米娅',
                    'text': '以手改内容为准。',
                  }),
                ]),
              ]),
            ],
          );
          final stale = sampleProject(title: '旧工作副本标题');
          final store = MemoryAgentSessionStore();
          await store.write(
            manual.id,
            AgentProjectSessionData(
              projectId: manual.id,
              workingProjectJson: stale.toJson(),
            ),
          );

          final reopened = await EditorWorkspaceService.open(
            project: manual,
            sessionStore: store,
          );
          expect(reopened.project.title, '手动修改后的标题');
          expect(reopened.project.scenes.single.title, '手动幕');
          expect(
            reopened
                .project
                .scenes
                .single
                .beats
                .single
                .commands
                .single
                .args['text'],
            '以手改内容为准。',
          );
          expect(reopened.refs.matches(reopened.project), isTrue);
        }
    });

    test('回退快照保存、倒序列表、读取校验、路径穿越防护与最近 5 份上限', () async {
        final store = MemoryAgentSessionStore();
        final ws = await EditorWorkspaceService.open(
          project: sampleProject(title: '快照标题'),
          sessionStore: store,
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
            {'op': 'set_metadata', 'title': '保存前标题'},
          ],
        );
        final saved = await ws.saveRollbackSnapshot(label: 'manual');
        expect(saved, startsWith('rollback_'));
        expect(saved, endsWith('.json'));
        expect(await ws.listRollbackSnapshots(), [saved]);
        final loaded = await ws.loadRollbackSnapshot(saved);
        expect(loaded?.title, '保存前标题');

        expect(await ws.loadRollbackSnapshot('../$saved'), isNull);
        expect(await ws.loadRollbackSnapshot('rollback_../x.json'), isNull);
        expect(await ws.loadRollbackSnapshot('not_snapshot.json'), isNull);
        expect(await ws.loadRollbackSnapshot('rollback_missing.json'), isNull);
        await store.writeTemp(
          ws.projectId,
          'rollback_bad.json',
          Uint8List.fromList([1, 2, 3]),
        );
        expect(await ws.loadRollbackSnapshot('rollback_bad.json'), isNull);

        {
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
          );
          for (var i = 0; i < 7; i++) {
            await ws.saveRollbackSnapshot(label: 's$i');
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          final names = await ws.listRollbackSnapshots();
          expect(names.length, 5);
          // 列表按时间倒序：最新保存的在最前
          expect(names.first.compareTo(names.last), greaterThan(0));
        }
    });

    test('会话索引持久化、重开恢复、激活切换、稳定排序与 story_patch 保留索引', () async {
        final store = MemoryAgentSessionStore();
        final project = sampleProject();
        final ws = await EditorWorkspaceService.open(
          project: project,
          sessionStore: store,
        );
        expect(ws.activeConversationId, isNull);
        expect(ws.conversations, isEmpty);

        await ws.upsertConversationSummary(
          AgentConversationSummary(
            id: 'conv-old',
            title: '较早对话',
            createdAt: DateTime.utc(2026, 12, 20),
            updatedAt: DateTime.utc(2026, 12, 21),
          ),
        );
        await ws.upsertConversationSummary(
          AgentConversationSummary(
            id: 'conv-new',
            title: '最新对话',
            previewText: '预览',
            messageCount: 4,
            turnCount: 2,
            isCustomTitle: true,
            hasCompressedHistory: true,
            lastProjectRevision: 3,
            createdAt: DateTime.utc(2026, 12, 21),
            updatedAt: DateTime.utc(2026, 12, 23),
          ),
          setActive: true,
        );
        expect(ws.activeConversationId, 'conv-new');
        expect(ws.conversations.map((c) => c.id), ['conv-new', 'conv-old']);

        await store.writeConversation(
          project.id,
          AgentConversationData(
            conversationId: 'conv-new',
            summary: ws.conversations.first,
            messages: const [
              {'id': 'm1', 'text': '你好'},
            ],
          ),
        );

        final refreshed = await store.read(project.id);
        expect(refreshed.activeConversationId, 'conv-new');
        expect(refreshed.conversations.length, 2);
        expect(refreshed.conversations.first.title, '最新对话');
        expect(refreshed.conversations.first.messageCount, 4);
        expect(refreshed.conversations.first.turnCount, 2);
        expect(refreshed.conversations.first.isCustomTitle, isTrue);
        expect(refreshed.conversations.first.hasCompressedHistory, isTrue);
        expect(refreshed.conversations.first.lastProjectRevision, 3);
        expect(refreshed.conversations.first.previewText, '预览');

        final reopened = await EditorWorkspaceService.open(
          project: project,
          sessionStore: store,
        );
        expect(reopened.activeConversationId, 'conv-new');
        expect(reopened.conversations.map((c) => c.id), ['conv-new', 'conv-old']);
        expect(await store.readConversation(project.id, 'conv-new'), isNotNull);

        await reopened.setActiveConversationId('conv-old');
        expect((await store.read(project.id)).activeConversationId, 'conv-old');

        final removed = await reopened.removeConversationSummary(
          'conv-old',
          nextActiveConversationId: 'conv-new',
          updateActive: true,
        );
        expect(removed, isTrue);
        expect(reopened.activeConversationId, 'conv-new');
        expect(reopened.conversations.map((c) => c.id), ['conv-new']);
        final afterRemove = await store.read(project.id);
        expect(afterRemove.conversations.map((c) => c.id), ['conv-new']);
        expect(afterRemove.activeConversationId, 'conv-new');

        expect(await reopened.removeConversationSummary('missing'), isFalse);

        await reopened.clearConversationSummaries();
        expect(reopened.activeConversationId, isNull);
        expect(reopened.conversations, isEmpty);
        final afterClear = await store.read(project.id);
        expect(afterClear.activeConversationId, isNull);
        expect(afterClear.conversations, isEmpty);

        {
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
          );
          final sameTime = DateTime.utc(2026, 12, 22);
          for (final id in ['a', 'b', 'c']) {
            await ws.upsertConversationSummary(
              AgentConversationSummary(
                id: id,
                createdAt: sameTime,
                updatedAt: sameTime,
              ),
            );
          }
          expect(ws.conversations.map((c) => c.id), ['a', 'b', 'c']);

          await ws.upsertConversationSummary(
            AgentConversationSummary(
              id: 'b',
              title: '更新后的 b',
              createdAt: sameTime,
              updatedAt: DateTime.utc(2026, 12, 23),
            ),
          );
          expect(ws.conversations.map((c) => c.id), ['b', 'a', 'c']);
          expect(ws.conversations.first.title, '更新后的 b');
        }

        {
          final store = MemoryAgentSessionStore();
          final project = sampleProject();
          final ws = await EditorWorkspaceService.open(
            project: project,
            sessionStore: store,
          );
          await ws.upsertConversationSummary(
            AgentConversationSummary(
              id: 'conv-1',
              title: '保留的对话',
              createdAt: DateTime.utc(2026, 12, 20),
              updatedAt: DateTime.utc(2026, 12, 22),
            ),
            setActive: true,
          );
          final writer = ws.openSession(
            ownerKind: EditorSessionOwnerKind.builtinAgent,
            permission: const SessionPermission.readWrite(),
          );
          await ws.applyPatch(
            sessionId: writer.id,
            leaseToken: writer.leaseToken!,
            baseRevision: 0,
            operations: [
              {'op': 'set_metadata', 'title': '改标题'},
            ],
          );

          final stored = await store.read(project.id);
          expect(stored.activeConversationId, 'conv-1');
          expect(stored.conversations.single.title, '保留的对话');
          expect(stored.workingCopy?.title, '改标题');
          expect(stored.workingCopy?.revision, 1);
        }
    });

    test('upsertConversationSummary 默认上限 50、淘汰最旧非激活对话并清理明细', () async {
        expect(maxConversationsPerProject, 50);
        final store = MemoryAgentSessionStore();
        final project = sampleProject();
        final ws = await EditorWorkspaceService.open(
          project: project,
          sessionStore: store,
        );
        final t0 = DateTime.utc(2026, 1, 1);
        final active = AgentConversationSummary(
          id: 'conv-active',
          title: '当前激活',
          createdAt: t0,
          updatedAt: t0,
        );
        await ws.upsertConversationSummary(active, setActive: true);
        await store.writeConversation(
          project.id,
          AgentConversationData(conversationId: active.id, summary: active),
        );
        final evictedAll = <String>[];
        for (var i = 0; i < 3; i++) {
          final summary = AgentConversationSummary(
            id: 'conv-$i',
            createdAt: DateTime.utc(2026, 1, 2),
            updatedAt: DateTime.utc(2026, 1, 2, 0, i),
          );
          await store.writeConversation(
            project.id,
            AgentConversationData(conversationId: summary.id, summary: summary),
          );
          evictedAll.addAll(
            await ws.upsertConversationSummary(summary, maxConversations: 2),
          );
        }
        expect(ws.conversations.map((c) => c.id), ['conv-2', 'conv-active']);
        expect(evictedAll, ['conv-0', 'conv-1']);
        expect(ws.activeConversationId, 'conv-active');
        expect(ws.conversations.any((c) => c.id == 'conv-0'), isFalse);
        expect(await store.readConversation(project.id, 'conv-active'), isNotNull);
        expect(await store.readConversation(project.id, 'conv-2'), isNotNull);
        expect(await store.readConversation(project.id, 'conv-0'), isNull);
        expect(await store.readConversation(project.id, 'conv-1'), isNull);
        final stored = await store.read(project.id);
        expect(stored.conversations.length, 2);
        expect(stored.conversations.first.id, 'conv-2');

        // 自定义 maxConversations=1 时仍保护激活对话。
        final store2 = MemoryAgentSessionStore();
        final ws2 = await EditorWorkspaceService.open(
          project: project,
          sessionStore: store2,
        );
        await ws2.upsertConversationSummary(active, setActive: true);
        final evicted = await ws2.upsertConversationSummary(
          AgentConversationSummary(
            id: 'newer',
            createdAt: t0,
            updatedAt: t0.add(const Duration(hours: 1)),
          ),
          maxConversations: 1,
        );
        expect(evicted, ['newer']);
        expect(ws2.conversations.map((c) => c.id), ['conv-active']);
        expect(ws2.activeConversationId, 'conv-active');
        final evicted2 = await ws2.upsertConversationSummary(
          AgentConversationSummary(
            id: 'newest',
            createdAt: t0,
            updatedAt: t0.add(const Duration(hours: 2)),
          ),
          setActive: true,
          maxConversations: 1,
        );
        expect(evicted2, ['conv-active']);
        expect(ws2.conversations.map((c) => c.id), ['newest']);
        expect(ws2.activeConversationId, 'newest');
    });
  });

  group('补丁契约、官方资源校验、继承与素材详情', () {
    test('storyValidate 本地素材与官方立绘/背景/音频校验并忽略占位键', () async {
        final project = EditorProject(
          id: 'a' * 32,
          title: '本地素材校验',
          scenes: [
            EditorScene('第一幕', [
              StoryBeat('分镜', [
                const EditCommand('dialogue', {'text': 'local_只是台词'}),
                const EditCommand(
                  'background',
                  {},
                  '[Background(image="local_missing")]',
                ),
              ]),
            ]),
          ],
        );
        final ws = await EditorWorkspaceService.open(
          project: project,
          sessionStore: MemoryAgentSessionStore(),
        );
        final validation = await ws.storyValidate();
        final missing = validation.missingAssets.single;
        expect(missing['assetKey'], 'local_missing');
        expect(missing['commandRef'], ws.refs.commandRefAt(0, 0, 1));

        {
          final catalog = MediaCatalog(
            variables: const {'bgm_main': 'sound_beta_2/music/bgm_main'},
            characters: const {
              'char_002_amiya': {
                'size': {'x': 1, 'y': 1},
                'pos': {'x': 0, 'y': 0},
                'array': [
                  {'image': 'char/0', 'body': 0, 'index': 0, 'alias': ''},
                  {'image': 'char/1', 'body': 0, 'index': 1, 'alias': ''},
                ],
              },
            },
            backgroundPpu: const {'bg_corridor': 1},
          );
          final project = EditorProject(
            id: 'a' * 32,
            title: '官方资源校验',
            scenes: [
              EditorScene('第一幕', [
                StoryBeat('分镜', [
                  const EditCommand('charslot', {'name': '阿米娅'}),
                  const EditCommand('character', {
                    'name': 'char_empty',
                    'name2': 'char_002_amiya',
                  }),
                  const EditCommand('background', {'image': 'bg_corridor'}),
                  const EditCommand('background', {'image': 'bg_unknown'}),
                  const EditCommand('playmusic', {'key': r'$bgm_main'}),
                  const EditCommand('playmusic', {'key': r'$missing'}),
                  const EditCommand('playsound', {'intro': 'bad_intro'}),
                ]),
              ]),
            ],
          );
          final ws = await EditorWorkspaceService.open(
            project: project,
            sessionStore: MemoryAgentSessionStore(),
            materialIndex: EditorMaterialIndex(
              data: const EditorMaterialIndexData(),
            ),
            catalog: catalog,
          );
          final result = await ws.storyValidate();
          final keys = result.missingAssets
              .map((entry) => entry['assetKey'])
              .toList();
          expect(
            keys,
            containsAll(['阿米娅', r'$missing', 'bad_intro', 'bg_unknown']),
          );
          expect(keys, isNot(contains('char_002_amiya')));
          expect(keys, isNot(contains('char_empty')));
          expect(keys, isNot(contains('bg_corridor')));
          expect(keys, isNot(contains(r'$bgm_main')));
          final characterEntry = result.missingAssets.firstWhere(
            (entry) => entry['assetKey'] == '阿米娅',
          );
          expect(characterEntry['message'], contains('官方立绘键'));
          expect(characterEntry['message'], contains('char_002_amiya_1'));
        }
    });

    test('assetPreview 返回差分/形象/提示，命中非主形象键并可在无索引时回退官方目录', () async {
        final catalog = MediaCatalog(
          variables: const {},
          characters: const {
            'char_002_amiya': {
              'size': {'x': 1, 'y': 1},
              'pos': {'x': 0, 'y': 0},
              'array': [
                {'image': 'char/0', 'body': 0, 'index': 0, 'alias': ''},
                {'image': 'char/1', 'body': 0, 'index': 1, 'alias': ''},
                {'image': 'char/2', 'body': 0, 'index': 2, 'alias': ''},
              ],
            },
          },
          backgroundPpu: const {},
        );
        final ws = await EditorWorkspaceService.open(
          project: sampleProject(),
          sessionStore: MemoryAgentSessionStore(),
          materialIndex: EditorMaterialIndex(
            data: const EditorMaterialIndexData(
              characterArt: {
                'char_002_amiya': MaterialMetadata(
                  label: '阿米娅',
                  expressions: {'#1': '默认', '#2': '微笑'},
                ),
              },
            ),
          ),
          catalog: catalog,
        );

        final preview = await ws.assetPreview(assetKey: 'char_002_amiya');
        expect(preview['key'], 'char_002_amiya');
        expect(preview['kind'], 'character');
        expect(preview['variantCount'], greaterThanOrEqualTo(2));
        expect(preview['variants'], isA<List>());
        final variants = preview['variants'] as List;
        expect(variants.first['key'], 'char_002_amiya');
        expect(variants.first['expression'], '默认');
        expect(variants.first['label'], contains('默认'));
        final smiling = variants.firstWhere(
          (variant) => variant['key'] == 'char_002_amiya#2',
        );
        expect(smiling['expression'], '微笑');
        expect(smiling['label'], contains('微笑'));
        expect(preview['appearances'], isA<List>());
        expect(preview['appearances'] as List, isNotEmpty);
        expect(preview['usageHint'], contains('charslot.name'));
        expect(preview['usageHint'], contains('不要填写中文显示名'));

        final byKeyword = await ws.assetPreview(keyword: 'amiya');
        expect((byKeyword['items'] as List).single['key'], 'char_002_amiya');

        final missing = await ws.assetPreview(assetKey: 'no_such_asset');
        expect(missing['items'], isA<List>());
        expect(missing['note'], isNotEmpty);

        final blankKeyFallback = await ws.assetPreview(
          assetKey: '   ',
          keyword: 'amiya',
        );
        expect(
          (blankKeyFallback['items'] as List).single['key'],
          'char_002_amiya',
        );

        final withVariant = await ws.assetPreview(assetKey: 'char_002_amiya#2');
        expect(withVariant['key'], 'char_002_amiya');
        expect(withVariant['variantCount'], greaterThanOrEqualTo(2));
        expect(withVariant['usageHint'], contains('charslot.name'));

        {
          final catalog = MediaCatalog(
            variables: const {},
            characters: const {
              'char_002_amiya': {
                'size': {'x': 1, 'y': 1},
                'pos': {'x': 0, 'y': 0},
                'array': [
                  {'image': 'char/a0', 'body': 0, 'index': 0, 'alias': ''},
                ],
              },
              'char_002_amiya_1': {
                'size': {'x': 1, 'y': 1},
                'pos': {'x': 0, 'y': 0},
                'array': [
                  {'image': 'char/b0', 'body': 0, 'index': 0, 'alias': ''},
                  {'image': 'char/b1', 'body': 0, 'index': 1, 'alias': ''},
                ],
              },
            },
            backgroundPpu: const {},
          );
          final characters = CharacterIndex.fromJson({
            'schema': 1,
            'coverage': {'complete': true},
            'stories': <String, dynamic>{},
            'people': [
              {
                'id': 'op:char_002_amiya',
                'name': '阿米娅',
                'kind': 'operator',
                'detailFile': characterDetailFilename('op:char_002_amiya'),
              },
            ],
          });
          final ws = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
            materialIndex: EditorMaterialIndex(
              characters: characters,
              data: const EditorMaterialIndexData(
                characterArt: {
                  'char_002_amiya': MaterialMetadata(
                    label: '阿米娅',
                    personId: 'op:char_002_amiya',
                    scriptCount: 100,
                  ),
                  'char_002_amiya_1': MaterialMetadata(
                    label: '阿米娅',
                    personId: 'op:char_002_amiya',
                    scriptCount: 10,
                  ),
                },
              ),
            ),
            catalog: catalog,
          );

          final preview = await ws.assetPreview(assetKey: 'char_002_amiya_1');
          expect(preview['key'], 'char_002_amiya');
          expect(preview['variantCount'], 2);
          expect((preview['variants'] as List).first['key'], 'char_002_amiya_1');
          expect((preview['appearances'] as List).length, 2);

          final noIndexWs = await EditorWorkspaceService.open(
            project: sampleProject(),
            sessionStore: MemoryAgentSessionStore(),
            catalog: catalog,
          );
          final direct = await noIndexWs.assetPreview(
            assetKey: 'char_002_amiya_1#2',
          );
          expect(direct['kind'], 'character');
          expect(direct['variantCount'], 2);
          expect((direct['variants'] as List).first['key'], 'char_002_amiya_1');
        }
    });

    test('assetPreview 对本地和暂存音频返回声学特征，解析失败时优雅降级', () async {
      final samples = Float32List(8000);
      for (var i = 2000; i < samples.length; i++) {
        samples[i] = 0.25;
      }
      final wav = encodePcm16Wav(samples, sampleRate: 8000);
      final projectAudio = EditorAsset.create('bgm.wav', wav);
      final ws = await EditorWorkspaceService.open(
        project: sampleProject().copyWith(assets: {projectAudio.key: projectAudio}),
        sessionStore: MemoryAgentSessionStore(),
        audioFeatureExtractor: AudioFeatureExtractor(
          externalDecoder: (bytes, formatHint) async {
            throw StateError('解码器异常');
          },
        ),
      );
      final writer = ws.openSession(
        ownerKind: EditorSessionOwnerKind.mcp,
        permission: const SessionPermission.readWrite(),
      );
      final stagedWav = await ws.assetImport(
        sessionId: writer.id,
        leaseToken: writer.leaseToken!,
        bytes: encodePcm16Wav(Float32List(4000), sampleRate: 8000),
        name: 'staged.wav',
      );
      final stagedMp3 = await ws.assetImport(
        sessionId: writer.id,
        leaseToken: writer.leaseToken!,
        bytes: mp3Bytes(),
        name: 'fallback.mp3',
      );

      final localPreview = await ws.assetPreview(assetKey: projectAudio.key);
      final localFeatures = localPreview['audioFeatures'] as Map;
      expect(localFeatures['available'], isTrue);
      expect(localFeatures['totalDurationMs'], 1000.0);

      final stagedPreview = await ws.assetPreview(assetKey: stagedWav.assetKey);
      final stagedFeatures = stagedPreview['audioFeatures'] as Map;
      expect(stagedFeatures['available'], isTrue);
      expect(stagedFeatures['totalDurationMs'], 500.0);

      final failedPreview = await ws.assetPreview(assetKey: stagedMp3.assetKey);
      final failedFeatures = failedPreview['audioFeatures'] as Map;
      expect(failedFeatures['available'], isFalse);
      expect(failedFeatures['unavailableReason'], contains('解码器异常'));
    });
  });
}

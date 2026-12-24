import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('FileAgentSessionStore 原子持久化与作品隔离', () {
    late Directory tempDir;
    late FileAgentSessionStore store;
    const projectA = '0123456789abcdef0123456789abcdef';
    const projectB = 'fedcba9876543210fedcba9876543210';

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ark_agent_store_test_');
      store = FileAgentSessionStore(tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('完整读写会话数据、重启恢复且不触碰 assets 目录', () async {
      final data = AgentProjectSessionData(
        projectId: projectA,
        messages: const [
          {'role': 'user', 'text': '把这四格排成 25 秒短剧'},
          {'role': 'assistant', 'text': '收到，台词保持逐字不变'},
        ],
        originalSentences: [
          OriginalSentenceEntry(
            id: 'sent-1',
            text: '外面下雨了。',
            sceneRef: 's1',
            beatRef: 'b1',
            commandRef: 'c1',
            sourceRevision: 1,
            createdAt: DateTime.utc(2026, 12, 22),
          ),
        ],
        constraints: const [
          ConfirmedConstraint(
            id: 'con-1',
            text: '台词一字不改',
            kind: ConstraintKind.hardRequirement,
            source: 'user',
          ),
          ConfirmedConstraint(
            id: 'con-2',
            text: '第四格保持安静',
            kind: ConstraintKind.inference,
            source: 'assistant',
          ),
        ],
        requestRecords: const {
          'edit-001': RequestRecord(
            requestId: 'edit-001',
            requestHash: 'abc123',
            resultSummary: '插入 2 条指令',
            revision: 2,
          ),
        },
        unknownBilling: const [
          UnknownBillingRecord(
            requestId: 'img-009',
            tool: 'image_propose',
            note: '连接中断，结果未知，可能已计费',
          ),
        ],
        pendingCandidates: const [
          PendingCandidate(
            id: 'cand-1',
            kind: 'background',
            assetKey: 'local_deadbeef',
            summary: '雨夜站台候选图',
            payload: {'proposalId': 'prop-1'},
          ),
        ],
        workingCopy: const WorkingCopyMeta(
          copyId: 'copy-1',
          sourceProjectId: projectA,
          title: '测试作品',
          revision: 2,
          baseFingerprint: 'fp-0',
          dirty: true,
        ),
      );

      await store.write(projectA, data);
      await store.writeTemp(projectA, 'cand_1.png', Uint8List.fromList([1, 2, 3, 4]));

      // 验证存储路径位于独立 agent_sessions 与 agent_temp 子目录，不混入 assets/<id>/
      expect(
        File('${tempDir.path}/agent_sessions/$projectA.json').existsSync(),
        isTrue,
      );
      expect(Directory('${tempDir.path}/assets').existsSync(), isFalse);
      expect(await store.tempSizeForProject(projectA), 4);

      // 模拟重启新建实例读取
      final reopened = FileAgentSessionStore(tempDir);
      final restored = await reopened.read(projectA);
      expect(restored.messages.length, 2);
      expect(restored.originalSentences.single.text, '外面下雨了。');
      expect(restored.constraints.length, 2);
      expect(restored.constraints.first.kind, ConstraintKind.hardRequirement);
      expect(restored.requestRecords['edit-001']?.revision, 2);
      expect(restored.unknownBilling.single.requestId, 'img-009');
      expect(restored.pendingCandidates.single.payload['proposalId'], 'prop-1');
      expect(restored.workingCopy?.revision, 2);
      expect(await reopened.readTemp(projectA, 'cand_1.png'), [1, 2, 3, 4]);
    });

    test('deleteForProject 仅清理指定作品，不影响其他作品', () async {
      await store.write(projectA, AgentProjectSessionData(projectId: projectA));
      await store.write(projectB, AgentProjectSessionData(projectId: projectB));
      await store.writeTemp(projectA, 'a.bin', Uint8List.fromList([9, 8]));
      await store.writeTemp(projectB, 'b.bin', Uint8List.fromList([7, 6]));

      await store.deleteForProject(projectA);

      expect(
        File('${tempDir.path}/agent_sessions/$projectA.json').existsSync(),
        isFalse,
      );
      expect(await store.readTemp(projectA, 'a.bin'), isNull);
      expect(
        File('${tempDir.path}/agent_sessions/$projectB.json').existsSync(),
        isTrue,
      );
      expect(await store.readTemp(projectB, 'b.bin'), [7, 6]);
    });

    test('损坏的会话 JSON 回退为空数据，不抛未捕获异常', () async {
      final sessionFile = File('${tempDir.path}/agent_sessions/$projectA.json');
      await sessionFile.create(recursive: true);
      await sessionFile.writeAsString('{corrupted json');

      final data = await store.read(projectA);
      expect(data.projectId, projectA);
      expect(data.messages, isEmpty);
      expect(data.contextSummary, isNull);
      expect(data.compressedMessageCount, 0);
    });

    test('contextSummary 与 compressedMessageCount 往返、兼容旧数据并夹紧负数', () async {
      await store.write(
        projectA,
        AgentProjectSessionData(
          projectId: projectA,
          contextSummary: '压缩摘要',
          compressedMessageCount: 12,
        ),
      );
      final restored = await store.read(projectA);
      expect(restored.contextSummary, '压缩摘要');
      expect(restored.compressedMessageCount, 12);

      final legacy = AgentProjectSessionData.fromJson(
        {'projectId': projectA, 'messages': []},
        projectId: projectA,
      );
      expect(legacy.contextSummary, isNull);
      expect(legacy.compressedMessageCount, 0);

      final negative = AgentProjectSessionData.fromJson(
        {
          'projectId': projectA,
          'contextSummary': 123,
          'compressedMessageCount': -5,
        },
        projectId: projectA,
      );
      expect(negative.contextSummary, isNull);
      expect(negative.compressedMessageCount, 0);
    });
  });
}

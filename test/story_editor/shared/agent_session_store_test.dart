import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:flutter_test/flutter_test.dart';

AgentConversationSummary _summary(
  String id, {
  String? title,
  DateTime? updatedAt,
  int messageCount = 0,
}) => AgentConversationSummary(
  id: id,
  title: title ?? '对话 $id',
  createdAt: DateTime.utc(2026, 12, 20),
  updatedAt: updatedAt ?? DateTime.utc(2026, 12, 22),
  messageCount: messageCount,
);

AgentConversationData _conversation(
  String id, {
  String? contextSummary,
  int compressedMessageCount = 0,
}) => AgentConversationData(
  conversationId: id,
  summary: _summary(id, messageCount: 2),
  messages: [
    {'id': 'm1', 'role': 'user', 'text': '把这段排成短剧'},
    {'id': 'm2', 'role': 'assistant', 'text': '收到'},
  ],
  contextSummary: contextSummary,
  compressedMessageCount: compressedMessageCount,
  turnAttachments: const {
    'm1': [
      AgentPersistedTurnAttachment(
        id: 'att-1',
        name: 'bg.png',
        mimeType: 'image/png',
        sizeBytes: 1024,
        usages: ['background'],
        assetCategory: 'background',
        targetBeatHint: 'b1',
      ),
    ],
  },
);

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

    test('作品级 v2 读写并恢复全部字段，不触碰 assets 目录', () async {
      final data = AgentProjectSessionData(
        projectId: projectA,
        activeConversationId: 'conv-1',
        conversations: [
          _summary('conv-1', updatedAt: DateTime.utc(2026, 12, 23)),
          _summary('conv-2', updatedAt: DateTime.utc(2026, 12, 22)),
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
      await store.writeTemp(
        projectA,
        'cand_1.png',
        Uint8List.fromList([1, 2, 3, 4]),
      );

      final json = (await File('${tempDir.path}/agent_sessions/$projectA.json')
          .readAsString());
      expect(json, contains('"version":2'));
      expect(json, isNot(contains('"messages"')));
      expect(
        File('${tempDir.path}/agent_sessions/$projectA.json').existsSync(),
        isTrue,
      );
      expect(Directory('${tempDir.path}/assets').existsSync(), isFalse);
      expect(await store.tempSizeForProject(projectA), 4);

      final reopened = FileAgentSessionStore(tempDir);
      final restored = await reopened.read(projectA);
      expect(restored.schemaVersion, 2);
      expect(restored.activeConversationId, 'conv-1');
      expect(restored.conversations.map((c) => c.id), ['conv-1', 'conv-2']);
      expect(restored.conversations.first.title, '对话 conv-1');
      expect(restored.originalSentences.single.text, '外面下雨了。');
      expect(restored.requestRecords['edit-001']?.revision, 2);
      expect(restored.unknownBilling.single.requestId, 'img-009');
      expect(restored.pendingCandidates.single.payload['proposalId'], 'prop-1');
      expect(restored.workingCopy?.revision, 2);
      expect(await reopened.readTemp(projectA, 'cand_1.png'), [1, 2, 3, 4]);
    });

    test('对话明细往返（压缩摘要与附件元信息）且与作品文件分离', () async {
      await store.write(projectA, AgentProjectSessionData(projectId: projectA));
      final data = _conversation(
        'conv-1',
        contextSummary: '早期历史摘要',
        compressedMessageCount: 1,
      );
      await store.writeConversation(projectA, data);

      expect(
        store.conversationFile(projectA, 'conv-1').path,
        '${store.conversationsDirectory(projectA).path}'
        '${Platform.pathSeparator}conv-1.json',
      );
      expect(
        store.conversationsDirectory(projectA).path,
        '${store.sessionsDirectory.path}${Platform.pathSeparator}$projectA',
      );
      expect(
        File('${tempDir.path}/agent_sessions/$projectA/conv-1.json')
            .existsSync(),
        isTrue,
      );

      final restored = await FileAgentSessionStore(tempDir)
          .readConversation(projectA, 'conv-1');
      expect(restored, isNotNull);
      expect(restored!.conversationId, 'conv-1');
      expect(restored.schemaVersion, 2);
      expect(restored.summary.id, 'conv-1');
      expect(restored.summary.messageCount, 2);
      expect(restored.messages.length, 2);
      expect(restored.messages.first['text'], '把这段排成短剧');
      expect(restored.contextSummary, '早期历史摘要');
      expect(restored.compressedMessageCount, 1);
      expect(restored.turnAttachments['m1']!.single.id, 'att-1');
      expect(restored.turnAttachments['m1']!.single.usages, ['background']);
      expect(restored.turnAttachments['m1']!.single.targetBeatHint, 'b1');
    });

    test('对话明细损坏、id 不匹配或摘要缺失时返回 null', () async {
      final dir = store.conversationsDirectory(projectA);
      await dir.create(recursive: true);
      await File('${dir.path}/broken.json').writeAsString('{corrupted');
      expect(await store.readConversation(projectA, 'broken'), isNull);

      final other = _conversation('conv-x');
      await File('${dir.path}/mismatch.json').writeAsString(other.encode());
      expect(await store.readConversation(projectA, 'mismatch'), isNull);

      await File('${dir.path}/nosummary.json').writeAsString('{"messages":[]}');
      expect(await store.readConversation(projectA, 'nosummary'), isNull);

      expect(await store.readConversation(projectA, 'missing'), isNull);
    });

    test('非法 conversationId 路径穿越被拦截', () async {
      for (final bad in [
        '../evil',
        'a/b',
        r'a\b',
        '..',
        '',
        '.hidden',
        'a' * 65,
        'name with space',
      ]) {
        await expectLater(
          store.readConversation(projectA, bad),
          throwsA(isA<Exception>()),
          reason: 'readConversation 应拒绝 $bad',
        );
        await expectLater(
          store.writeConversation(projectA, _conversation('safe')),
          completes,
        );
        await expectLater(
          store.write(projectA, AgentProjectSessionData(projectId: projectA)),
          completes,
        );
        expect(
          () => store.conversationFile(projectA, bad),
          throwsA(isA<Exception>()),
          reason: 'conversationFile 应拒绝 $bad',
        );
      }
    });

    test('writeConversation 校验 data.conversationId 合法性', () async {
      final bad = AgentConversationData(
        conversationId: '../evil',
        summary: _summary('../evil'),
      );
      await expectLater(
        store.writeConversation(projectA, bad),
        throwsA(isA<Exception>()),
      );
    });

    test('deleteConversation 只删除指定对话', () async {
      await store.writeConversation(projectA, _conversation('conv-1'));
      await store.writeConversation(projectA, _conversation('conv-2'));

      await store.deleteConversation(projectA, 'conv-1');

      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      expect(await store.readConversation(projectA, 'conv-2'), isNotNull);
    });

    test('deleteAllConversations 清空对话目录但保留作品文件与暂存目录', () async {
      await store.write(
        projectA,
        AgentProjectSessionData(
          projectId: projectA,
          activeConversationId: 'conv-1',
          conversations: [_summary('conv-1')],
        ),
      );
      await store.writeConversation(projectA, _conversation('conv-1'));
      await store.writeConversation(projectA, _conversation('conv-2'));
      await store.writeTemp(projectA, 'keep.bin', Uint8List.fromList([5, 6]));

      await store.deleteAllConversations(projectA);

      expect(store.conversationsDirectory(projectA).existsSync(), isFalse);
      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      final session = await store.read(projectA);
      expect(session.activeConversationId, 'conv-1');
      expect(session.conversations.single.id, 'conv-1');
      expect(await store.readTemp(projectA, 'keep.bin'), [5, 6]);
    });

    test('deleteForProject 级联清理作品文件、对话目录与临时目录，不影响其他作品', () async {
      await store.write(projectA, AgentProjectSessionData(projectId: projectA));
      await store.write(projectB, AgentProjectSessionData(projectId: projectB));
      await store.writeConversation(projectA, _conversation('conv-1'));
      await store.writeConversation(projectB, _conversation('conv-1'));
      await store.writeTemp(projectA, 'a.bin', Uint8List.fromList([9, 8]));
      await store.writeTemp(projectB, 'b.bin', Uint8List.fromList([7, 6]));

      await store.deleteForProject(projectA);

      expect(
        File('${tempDir.path}/agent_sessions/$projectA.json').existsSync(),
        isFalse,
      );
      expect(store.conversationsDirectory(projectA).existsSync(), isFalse);
      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      expect(await store.readTemp(projectA, 'a.bin'), isNull);

      expect(
        File('${tempDir.path}/agent_sessions/$projectB.json').existsSync(),
        isTrue,
      );
      expect(await store.readConversation(projectB, 'conv-1'), isNotNull);
      expect(await store.readTemp(projectB, 'b.bin'), [7, 6]);
    });

    test('作品之间相同 conversationId 互不干扰', () async {
      await store.writeConversation(projectA, _conversation('conv-1'));
      await store.writeConversation(
        projectB,
        AgentConversationData(
          conversationId: 'conv-1',
          summary: _summary('conv-1', title: 'B 的对话'),
          messages: const [
            {'id': 'm1', 'role': 'user', 'text': 'B 的消息'},
          ],
        ),
      );

      await store.deleteConversation(projectA, 'conv-1');

      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      final b = await store.readConversation(projectB, 'conv-1');
      expect(b!.summary.title, 'B 的对话');
      expect(b.messages.single['text'], 'B 的消息');
    });

    test('并发写入同一作品串行执行，不产生 .tmp 残留或损坏文件', () async {
      final futures = <Future<void>>[];
      for (var i = 0; i < 20; i++) {
        futures.add(
          store.write(
            projectA,
            AgentProjectSessionData(
              projectId: projectA,
              activeConversationId: 'conv-$i',
              conversations: [_summary('conv-$i', title: '标题 $i')],
            ),
          ),
        );
        futures.add(
          store.writeConversation(
            projectA,
            AgentConversationData(
              conversationId: 'conv-$i',
              summary: _summary('conv-$i'),
              messages: [
                {'id': 'm1', 'text': '消息 $i'},
              ],
            ),
          ),
        );
      }
      await Future.wait(futures);

      final session = await store.read(projectA);
      expect(session.activeConversationId, isNotNull);
      expect(session.conversations.single.id, session.activeConversationId);
      for (var i = 0; i < 20; i++) {
        expect(await store.readConversation(projectA, 'conv-$i'), isNotNull);
      }
      final leftovers = <String>[];
      await for (final entity in tempDir.list(recursive: true)) {
        if (entity.path.endsWith('.tmp')) leftovers.add(entity.path);
      }
      expect(leftovers, isEmpty);
    });

    test('损坏的作品级 JSON 回退为空数据，不抛未捕获异常', () async {
      final sessionFile = File('${tempDir.path}/agent_sessions/$projectA.json');
      await sessionFile.create(recursive: true);
      await sessionFile.writeAsString('{corrupted json');

      final data = await store.read(projectA);
      expect(data.projectId, projectA);
      expect(data.schemaVersion, 2);
      expect(data.activeConversationId, isNull);
      expect(data.conversations, isEmpty);
    });
  });

  group('MemoryAgentSessionStore 与模型序列化', () {
    const projectA = '0123456789abcdef0123456789abcdef';
    const projectB = 'fedcba9876543210fedcba9876543210';

    test('对话读写、删除与 deleteForProject 级联清理且深拷贝隔离', () async {
      final store = MemoryAgentSessionStore();
      await store.write(
        projectA,
        AgentProjectSessionData(
          projectId: projectA,
          activeConversationId: 'conv-1',
          conversations: [_summary('conv-1')],
        ),
      );
      await store.write(projectB, AgentProjectSessionData(projectId: projectB));

      final source = _conversation('conv-1');
      await store.writeConversation(projectA, source);
      await store.writeConversation(projectB, _conversation('conv-1'));

      // 修改写入源对象与读取结果均不影响存储中的副本。
      source.messages.add({'id': 'x', 'text': '外部修改'});
      final first = await store.readConversation(projectA, 'conv-1');
      expect(first!.messages.length, 2);
      first.messages.clear();
      final second = await store.readConversation(projectA, 'conv-1');
      expect(second!.messages.length, 2);

      await store.deleteConversation(projectA, 'conv-1');
      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      expect(await store.readConversation(projectB, 'conv-1'), isNotNull);

      await store.deleteAllConversations(projectA);
      expect(await store.readConversation(projectA, 'conv-1'), isNull);
      expect(await store.readConversation(projectB, 'conv-1'), isNotNull);
      expect((await store.read(projectA)).activeConversationId, 'conv-1');

      await store.writeConversation(projectA, _conversation('conv-3'));
      await store.deleteForProject(projectA);
      expect(await store.readConversation(projectA, 'conv-3'), isNull);
      expect((await store.read(projectA)).activeConversationId, isNull);
      expect(await store.readConversation(projectB, 'conv-1'), isNotNull);
    });

    test('MemoryAgentSessionStore 校验非法 conversationId', () async {
      final store = MemoryAgentSessionStore();
      await expectLater(
        store.readConversation(projectA, '../evil'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        store.deleteConversation(projectA, 'a/b'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        store.writeConversation(
          projectA,
          AgentConversationData(conversationId: '..', summary: _summary('..')),
        ),
        throwsA(isA<Exception>()),
      );
    });

    test('AgentConversationSummary 序列化、copyWith 与非法字段夹紧', () {
      final summary = _summary('conv-1', messageCount: 3);
      final updated = summary.copyWith(
        title: '自定义标题',
        isCustomTitle: true,
        messageCount: 5,
      );
      expect(updated.title, '自定义标题');
      expect(updated.isCustomTitle, isTrue);
      expect(updated.messageCount, 5);
      expect(updated.id, 'conv-1');

      final restored = AgentConversationSummary.fromJson(updated.toJson());
      expect(restored!.title, '自定义标题');
      expect(restored.isCustomTitle, isTrue);
      expect(restored.messageCount, 5);

      final clamped = AgentConversationSummary.fromJson({
        'id': 'conv-2',
        'messageCount': -3,
        'turnCount': 'bad',
        'lastProjectRevision': -1,
        'previewText': 12,
        'createdAt': 'not-a-date',
      });
      expect(clamped, isNotNull);
      expect(clamped!.messageCount, 0);
      expect(clamped.turnCount, 0);
      expect(clamped.lastProjectRevision, 0);
      expect(clamped.previewText, '');
      expect(clamped.updatedAt, clamped.createdAt);

      expect(AgentConversationSummary.fromJson(null), isNull);
      expect(AgentConversationSummary.fromJson({'id': 1}), isNull);
      expect(AgentConversationSummary.fromJson({'id': ''}), isNull);
    });

    test('AgentPersistedTurnAttachment 序列化与夹紧', () {
      const attachment = AgentPersistedTurnAttachment(
        id: 'att-1',
        name: 'bg.png',
        mimeType: 'image/png',
        sizeBytes: 512,
        usages: ['background', 'preview'],
        assetCategory: 'background',
        targetBeatHint: 'b2',
      );
      final restored = AgentPersistedTurnAttachment.fromJson(
        attachment.toJson(),
      );
      expect(restored!.id, 'att-1');
      expect(restored.sizeBytes, 512);
      expect(restored.usages, ['background', 'preview']);
      expect(restored.targetBeatHint, 'b2');

      final clamped = AgentPersistedTurnAttachment.fromJson({
        'id': 'att-2',
        'sizeBytes': -10,
        'usages': ['ok', 3, null],
        'assetCategory': 9,
      });
      expect(clamped!.sizeBytes, 0);
      expect(clamped.usages, ['ok']);
      expect(clamped.assetCategory, isNull);
      expect(clamped.targetBeatHint, isNull);
      expect(AgentPersistedTurnAttachment.fromJson({'name': 'x'}), isNull);
    });

    test('AgentConversationData 解码容错与字段夹紧', () {
      final data = AgentConversationData(
        conversationId: 'conv-1',
        summary: _summary('conv-1'),
        contextSummary: '摘要',
        compressedMessageCount: -2,
      );
      expect(data.compressedMessageCount, 0);
      final decoded = AgentConversationData.decode(
        data.encode(),
        conversationId: 'conv-1',
      );
      expect(decoded, isNotNull);
      expect(decoded!.compressedMessageCount, 0);
      expect(decoded.contextSummary, '摘要');

      expect(
        AgentConversationData.decode('{broken', conversationId: 'conv-1'),
        isNull,
      );
      expect(
        AgentConversationData.decode('[]', conversationId: 'conv-1'),
        isNull,
      );
      expect(
        AgentConversationData.decode(data.encode(), conversationId: 'conv-2'),
        isNull,
      );
    });

    test('AgentProjectSessionData schema v2 解析忽略旧版消息字段并容忍损坏', () {
      final legacy = AgentProjectSessionData.fromJson({
        'projectId': projectA,
        'messages': [
          {'role': 'user', 'text': '旧消息'},
        ],
        'contextSummary': '旧摘要',
        'compressedMessageCount': 3,
      }, projectId: projectA);
      expect(legacy.schemaVersion, 2);
      expect(legacy.activeConversationId, isNull);
      expect(legacy.conversations, isEmpty);

      final corrupted = AgentProjectSessionData.decode(
        '{bad json',
        projectId: projectA,
      );
      expect(corrupted.projectId, projectA);
      expect(corrupted.conversations, isEmpty);
    });

    test('会话索引列表字段类型损坏时不抛 TypeError，保留其余合法字段', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'ark_agent_type_error_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) await tempDir.delete(recursive: true);
      });
      final store = FileAgentSessionStore(tempDir);
      final file = store.sessionFile(projectA);
      await file.parent.create(recursive: true);
      await file.writeAsString(
        '{"version":2,"projectId":"$projectA","activeConversationId":"conv-1",'
        '"conversations":{"bad":true},'
        '"originalSentences":"not-a-list",'
        '"unknownBilling":123,'
        '"pendingCandidates":false,'
        '"workingCopy":{"copyId":"c1","sourceProjectId":"$projectA",'
        '"title":"保留标题","revision":3,'
        '"stagedAssetKeys":"not-a-list",'
        '"pendingAttachmentKeys":{"k":"v"}}}',
      );

      final restored = await store.read(projectA);
      expect(restored.projectId, projectA);
      expect(restored.activeConversationId, 'conv-1');
      expect(restored.conversations, isEmpty);
      expect(restored.originalSentences, isEmpty);
      expect(restored.unknownBilling, isEmpty);
      expect(restored.pendingCandidates, isEmpty);
      expect(restored.workingCopy, isNotNull);
      expect(restored.workingCopy!.title, '保留标题');
      expect(restored.workingCopy!.revision, 3);
      expect(restored.workingCopy!.stagedAssetKeys, isEmpty);
      expect(restored.workingCopy!.pendingAttachmentKeys, isEmpty);
    });
  });
}

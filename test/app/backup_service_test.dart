import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/app/backup/webdav_client.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_progress.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/playback_checkpoint.dart';

import '../helpers/backup_fakes.dart';
import '../helpers/memory_cache.dart';
const _validHashA =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _validHashB =
    'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';


BackupConfig _configOnly() => const BackupConfig(
  activeProvider: BackupProviderType.webdav,
  webdav: WebDavConfig(
    baseUrl: 'https://dav.example.com/dav',
    username: 'doctor',
    password: 'secret',
  ),
  scope: BackupScope(
    includeConfig: true,
    includeCreations: false,
    includeStoryData: false,
  ),
);
const _testConfig = BackupConfig(
  activeProvider: BackupProviderType.webdav,
  webdav: WebDavConfig(
    baseUrl: 'https://dav.example.com/dav',
    username: 'doctor',
    password: 'secret',
  ),
  scope: BackupScope(
    includeConfig: true,
    includeStoryData: true,
    includeCreations: true,

  ),
);
const _allScopeConfig = allScopeBackupConfig;

void main() {
  group('BackupService 增量备份与恢复', () {
    test('首次全量上传，二次备份跳过未变更素材与作品', () async {
      final remote = MemoryBackupRemoteClient();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final editor = MemoryBackupEditorStorage();
      final repo = BackupConfigRepository(
        store: store,
        secretStore: MemoryBackupSecretStore(),
      );

      await store.setPlaybackProgress(
        PlaybackProgress(
          path: 'obt/main/level_main_01-01_beg',
          scriptHash: _validHashA,
          checkpoint: PlaybackCheckpoint(cursor: 10, trace: [0, 1, 2]),
          updatedAt: DateTime.utc(2026, 12, 10, 10),
        ),
      );
      await store.markStoryCompleted('obt/main/level_main_00-01_beg');
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.6),
      );

      final asset = EditorAsset.create(
        'bg.png',
        Uint8List.fromList([1, 2, 3, 4, 5]),
        width: 1280,
        height: 720,
      );
      final project = buildTestEditorProject(
        id: '11111111111111111111111111111111',
        title: '罗德岛日常',
        updatedAt: DateTime.utc(2026, 12, 10, 12),
        lineText: '博士，早上好。',
        asset: asset,
      );
      await editor.writeRawDraft(
        id: project.id,
        metadataBytes: project.encodeDraft(),
        assets: {asset.key: asset.bytes},
      );

      final service = BackupService(
        store: store,
        editorStorage: editor,
        configRepository: repo,
        remoteFactory: (_) => remote,
        appVersion: '1.4.1+17',
        deviceName: 'TestPC',
      );

      final first = await service.backup(_testConfig);
      expect(first.uploadedBlobs, 1);
      expect(first.reusedBlobs, 0);
      expect(first.uploadedProjects, 1);
      expect(first.skippedProjects, 0);
      expect(first.includedSettings, isTrue);

      final putsAfterFirst = remote.putCount;
      final second = await service.backup(_testConfig);
      expect(second.uploadedBlobs, 0);
      expect(second.reusedBlobs, 1);
      expect(second.uploadedProjects, 0);
      expect(second.skippedProjects, 1);
      // 第二次仅更新 manifest.json 一次。
      expect(remote.putCount - putsAfterFirst, 1);
    });

    test('智能合并恢复：进度取并集/较新，创作同 ID 冲突将旧版另存为副本', () async {
      final remote = MemoryBackupRemoteClient();

      // 设备 A 备份
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final editorA = MemoryBackupEditorStorage();
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeA.setPlaybackProgress(
        PlaybackProgress(
          path: 'story/conflict',
          scriptHash: _validHashA,
          checkpoint: PlaybackCheckpoint(cursor: 25, trace: [0, 1]),
          updatedAt: DateTime.utc(2026, 12, 11, 10),
        ),
      );
      await storeA.markStoryCompleted('story/only-remote-done');
      await storeA.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.5),
      );

      const sharedId = '22222222222222222222222222222222';
      final asset = EditorAsset.create(
        'cg.png',
        Uint8List.fromList([9, 8, 7, 6]),
        width: 1280,
        height: 720,
      );
      final remoteNewerProject = buildTestEditorProject(
        id: sharedId,
        title: '切尔诺伯格（远端新版）',
        updatedAt: DateTime.utc(2026, 12, 12, 12),
        lineText: '远端最新修改的对白',
        asset: asset,
      );
      await editorA.writeRawDraft(
        id: sharedId,
        metadataBytes: remoteNewerProject.encodeDraft(),
        assets: {asset.key: asset.bytes},
      );

      final serviceA = BackupService(
        store: storeA,
        editorStorage: editorA,
        configRepository: repoA,
        remoteFactory: (_) => remote,
      );
      await serviceA.backup(_testConfig);

      // 设备 B 本地已有旧版同 ID 作品、本地独有作品与更旧的阅读断点
      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final editorB = MemoryBackupEditorStorage();
      final repoB = BackupConfigRepository(
        store: storeB,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeB.setPlaybackProgress(
        PlaybackProgress(
          path: 'story/conflict',
          scriptHash: _validHashA,
          checkpoint: PlaybackCheckpoint(cursor: 5, trace: [0]),
          updatedAt: DateTime.utc(2026, 12, 10, 8),
        ),
      );
      await storeB.setPlaybackProgress(
        PlaybackProgress(
          path: 'story/only-local',
          scriptHash: _validHashB,
          checkpoint: PlaybackCheckpoint(cursor: 3, trace: [0]),
          updatedAt: DateTime.utc(2026, 12, 10, 9),
        ),
      );
      await storeB.markStoryCompleted('story/only-local-done');

      final localOlderProject = buildTestEditorProject(
        id: sharedId,
        title: '切尔诺伯格（本地旧版）',
        updatedAt: DateTime.utc(2026, 12, 11, 8),
        lineText: '本地旧对白',
        asset: asset,
      );
      final localUniqueProject = buildTestEditorProject(
        id: '33333333333333333333333333333333',
        title: '仅本地存在的草稿',
        updatedAt: DateTime.utc(2026, 12, 11, 9),
        lineText: '保留我',
      );
      await editorB.writeRawDraft(
        id: localOlderProject.id,
        metadataBytes: localOlderProject.encodeDraft(),
        assets: {asset.key: asset.bytes},
      );
      await editorB.writeRawDraft(
        id: localUniqueProject.id,
        metadataBytes: localUniqueProject.encodeDraft(),
      );

      final serviceB = BackupService(
        store: storeB,
        editorStorage: editorB,
        configRepository: repoB,
        remoteFactory: (_) => remote,
      );
      final restored = await serviceB.restore(
        _testConfig,
        mode: BackupRestoreMode.merge,
      );

      expect(restored.restoredProgress, isTrue);
      expect(restored.restoredSettings, isTrue);
      expect(restored.updatedProjects, 1);
      expect(restored.conflictCopies, 1);
      expect(restored.deletedProjects, 0);

      // 已读列表应为并集，冲突断点应采用较新的远端记录，本地独有断点保留。
      expect(
        storeB.completedStories,
        {'story/only-local-done', 'story/only-remote-done'},
      );
      expect(storeB.getPlaybackProgress('story/conflict')?.checkpoint.cursor, 25);
      expect(storeB.getPlaybackProgress('story/only-local')?.checkpoint.cursor, 3);
      expect(storeB.playbackSettings.lightTheme, isTrue);
      expect(storeB.playbackSettings.master, 0.5);

      // 本地应有 3 篇作品：原 ID 为远端新版 + 冲突副本（本地旧版）+ 本地独有草稿。
      final draftsAfter = await editorB.listRawDrafts();
      expect(draftsAfter, hasLength(3));
      final primary = draftsAfter.firstWhere((d) => d.id == sharedId);
      expect(primary.title, '切尔诺伯格（远端新版）');
      final copy = draftsAfter.firstWhere((d) => d.title.contains('冲突副本'));
      expect(copy.title, startsWith('切尔诺伯格（本地旧版）'));
      expect(await editorB.readAssetBytes(copy.id, asset.key), asset.bytes);
    });

    test('覆盖模式恢复会清理本地独有作品并替换阅读进度', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final editorA = MemoryBackupEditorStorage();
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeA.markStoryCompleted('story/remote');
      final serviceA = BackupService(
        store: storeA,
        editorStorage: editorA,
        configRepository: repoA,
        remoteFactory: (_) => remote,
      );
      await serviceA.backup(_testConfig);

      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final editorB = MemoryBackupEditorStorage();
      final repoB = BackupConfigRepository(
        store: storeB,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeB.markStoryCompleted('story/local-only');
      final localOnly = buildTestEditorProject(
        id: '44444444444444444444444444444444',
        title: '会被清理的本地作品',
        updatedAt: DateTime.utc(2026, 12, 12),
        lineText: 'bye',
      );
      await editorB.writeRawDraft(
        id: localOnly.id,
        metadataBytes: localOnly.encodeDraft(),
      );

      final serviceB = BackupService(
        store: storeB,
        editorStorage: editorB,
        configRepository: repoB,
        remoteFactory: (_) => remote,
      );
      final result = await serviceB.restore(
        _testConfig,
        mode: BackupRestoreMode.overwrite,
      );
      expect(result.deletedProjects, 1);
      expect(storeB.completedStories, {'story/remote'});
      expect(await editorB.listRawDrafts(), isEmpty);
    });

    test('远端清单版本高于客户端时拒绝解析并提示升级', () async {
      final futureManifest = Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'schemaVersion': backupSchemaVersion + 1,
            'appVersion': '9.0.0',
            'updatedAt': '2026-12-12T00:00:00Z',
            'deviceName': 'Future',
          }),
        ),
      );
      expect(
        () => BackupManifest.decodeBytes(futureManifest),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('请先更新应用'),
          ),
        ),
      );
    });

    test('内容寻址对象保证中途取消后旧快照仍完整可恢复', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final editorA = MemoryBackupEditorStorage();
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeA.markStoryCompleted('story/v1');
      final serviceA = BackupService(
        store: storeA,
        editorStorage: editorA,
        configRepository: repoA,
        remoteFactory: (_) => remote,
        appVersionProvider: () => '1.5.0+20',
      );
      await serviceA.backup(_testConfig);

      // 确认 appVersionProvider 写入了动态版本号。
      final firstManifest = await serviceA.fetchRemoteManifest(_testConfig);
      expect(firstManifest!.appVersion, '1.5.0+20');

      // 第二次备份修改进度，但在提交 manifest 之前取消。
      await storeA.markStoryCompleted('story/v2');
      final cancelToken = BackupCancelToken();
      await expectLater(
        serviceA.backup(
          _testConfig,
          cancelToken: cancelToken,
          onProgress: (p) {
            if (p.stage.contains('提交远端备份清单')) {
              cancelToken.cancel();
            }
          },
        ),
        throwsA(
          isA<BackupException>().having((e) => e.isCancelled, 'cancelled', isTrue),
        ),
      );

      // 另一台设备恢复仍应完整拿到 v1，不会因旧固定路径被覆盖而校验失败。
      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final serviceB = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (_) => remote,
      );
      await serviceB.restore(_testConfig, mode: BackupRestoreMode.merge);
      expect(storeB.completedStories, {'story/v1'});
    });

    test('恢复两阶段校验失败时不污染本地进度，且严格校验 position 哈希', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final editorA = MemoryBackupEditorStorage();
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeA.markStoryCompleted('story/from-remote');
      final project = buildTestEditorProject(
        id: '55555555555555555555555555555555',
        title: '带游标作品',
        updatedAt: DateTime.utc(2026, 12, 12, 10),
        lineText: '内容',
      );
      await editorA.writeRawDraft(
        id: project.id,
        metadataBytes: project.encodeDraft(),
        positionBytes: Uint8List.fromList(utf8.encode('{"scene":0,"beat":0}')),
      );
      final serviceA = BackupService(
        store: storeA,
        editorStorage: editorA,
        configRepository: repoA,
        remoteFactory: (_) => remote,
      );
      await serviceA.backup(_testConfig);

      // 篡改远端 position 内容寻址对象。
      final manifest = (await serviceA.fetchRemoteManifest(_testConfig))!;
      final posPath = manifest.projectPositionPath(manifest.projects.single);
      remote.objects[posPath] = Uint8List.fromList(utf8.encode('{"tampered":1}'));

      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      await storeB.markStoryCompleted('story/local-only');
      final editorB = MemoryBackupEditorStorage();
      final serviceB = BackupService(
        store: storeB,
        editorStorage: editorB,
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (_) => remote,
      );

      await expectLater(
        serviceB.restore(_testConfig, mode: BackupRestoreMode.overwrite),
        throwsA(
          isA<BackupException>().having(
            (e) => e.message,
            'message',
            contains('游标校验失败'),
          ),
        ),
      );
      // 阶段一失败后，本地阅读进度完全未被覆盖或污染。
      expect(storeB.completedStories, {'story/local-only'});
    });

    test('备份前预检可识别远端独有作品与本地损坏草稿，且长标题冲突副本可正常解码并保留游标', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final editorA = MemoryBackupEditorStorage();
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      final longTitle = '很长的作品标题' * 16; // 112 字符
      const sharedId = '66666666666666666666666666666666';
      final projectA = buildTestEditorProject(
        id: sharedId,
        title: longTitle,
        updatedAt: DateTime.utc(2026, 12, 12, 12),
        lineText: '远端版本',
      );
      await editorA.writeRawDraft(
        id: sharedId,
        metadataBytes: projectA.encodeDraft(),
        positionBytes: Uint8List.fromList(utf8.encode('{"scene":0,"beat":0}')),
      );
      final serviceA = BackupService(
        store: storeA,
        editorStorage: editorA,
        configRepository: repoA,
        remoteFactory: (_) => remote,
      );
      await serviceA.backup(_testConfig);

      // 设备 B 无该作品，且本地存在 1 篇损坏草稿。
      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final editorB = MemoryBackupEditorStorage();
      editorB.drafts['77777777777777777777777777777777'] = Uint8List.fromList(
        utf8.encode('{corrupted-json'),
      );
      final serviceB = BackupService(
        store: storeB,
        editorStorage: editorB,
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (_) => remote,
      );

      final preflight = await serviceB.inspectBackupPlan(_testConfig);
      expect(preflight.hasWarnings, isTrue);
      expect(preflight.remoteOnlyProjects.map((e) => e.id), [sharedId]);
      expect(preflight.skippedCorruptedDrafts, 1);

      // 放一个同 ID 的本地旧版触发长标题冲突副本。
      final localOlder = buildTestEditorProject(
        id: sharedId,
        title: longTitle,
        updatedAt: DateTime.utc(2026, 12, 11, 8),
        lineText: '本地旧版',
      );
      await editorB.writeRawDraft(
        id: sharedId,
        metadataBytes: localOlder.encodeDraft(),
        positionBytes: Uint8List.fromList(utf8.encode('{"scene":0,"beat":0}')),
      );
      final restored = await serviceB.restore(
        _testConfig,
        mode: BackupRestoreMode.merge,
      );
      expect(restored.conflictCopies, 1);
      final validDrafts = await editorB.listRawDrafts();
      final copy = validDrafts.singleWhere((d) => d.id != sharedId);
      expect(copy.title.length, lessThanOrEqualTo(120));
      expect(copy.positionBytes, isNotNull);
      // 确认编辑器可正常完整解码该长标题冲突副本。
      final decodedCopy = EditorProject.decode(copy.metadataBytes);
      expect(decodedCopy.title, copy.title);
    });
  });

  group('AI 模型配置与 API Key 备份恢复', () {
    test('AI 配置与密钥随“配置”完整备份，二次备份跳过未变更对象且摘要不泄露密钥', () async {
      final remote = MemoryBackupRemoteClient();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final editor = MemoryBackupEditorStorage();
      final repo = BackupConfigRepository(
        store: store,
        secretStore: MemoryBackupSecretStore(),
      );
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final p1 = buildTestAiProvider('p1', header: 'remote');
      final p2 = buildTestAiProvider(
        'p2',
        baseUrl: 'https://api2.example.com/v1',
      );
      await aiRepo.saveChatConfig(
        AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [p1, p2],
        ),
      );
      await aiRepo.saveChatProvider(p1, newApiKey: 'sk-secret-p1', setActive: true);
      await aiRepo.saveChatProvider(p2, newApiKey: 'sk-secret-p2');
      await aiRepo.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'img-1',
        ),
        newApiKey: 'img-secret-key',
      );
      final service = BackupService(
        store: store,
        editorStorage: editor,
        configRepository: repo,
        aiSettingsRepository: aiRepo,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'TestPC',
      );

      final local = await service.inspectLocalSummary();
      expect(local.aiProviderCount, 2);
      expect(local.aiKeyCount, 3);
      expect(local.hasImageAiConfig, isTrue);

      final first = await service.backup(_configOnly());
      expect(first.includedAiSettings, isTrue);
      expect(first.aiProviderCount, 2);
      expect(first.aiKeyCount, 3);
      final summaryText = first.toSummaryText();
      expect(summaryText, isNot(contains('sk-secret-p1')));
      expect(summaryText, isNot(contains('sk-secret-p2')));
      expect(summaryText, isNot(contains('img-secret-key')));

      final manifest = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      expect(manifest.aiSettings, isNotNull);
      expect(manifest.aiSettings!.providerCount, 2);
      expect(manifest.aiSettings!.keyCount, 3);
      expect(manifest.aiSettings!.hasImageConfig, isTrue);
      final aiObjectPath = manifest.aiSettingsPath();
      final aiObjectBytes = remote.objects[aiObjectPath];
      expect(aiObjectBytes, isNotNull);
      final snapshot = AiSettingsSnapshot.decodeBytes(aiObjectBytes!);
      expect(snapshot.providerApiKeys['p1'], 'sk-secret-p1');
      expect(snapshot.providerApiKeys['p2'], 'sk-secret-p2');
      expect(snapshot.imageApiKey, 'img-secret-key');
      expect(snapshot.settings.chat.providers.first.compat.customHeaders, {
        'X-Test': 'remote',
      });
      expect(
        snapshot.settings.chat.providers.first.modelProfiles.keys,
        contains('model-1'),
      );
      expect(
        remote.objects.keys.where(
          (path) =>
              path.contains('agent_sessions') || path.contains('agent_temp'),
        ),
        isEmpty,
      );

      final putsAfterFirst = remote.putCount;
      final second = await service.backup(_configOnly());
      expect(second.includedAiSettings, isTrue);
      expect(remote.putCount - putsAfterFirst, 1);
      expect(remote.objects[aiObjectPath], isNotNull);
    });

    test('智能合并保留双方独有供应商、远端覆盖同 ID 配置并保留本地缺失密钥', () async {
      final remote = MemoryBackupRemoteClient();

      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      final aiA = AiSettingsRepository(
        store: storeA,
        secretStore: MemoryAiSecretStore(),
      );
      final remoteP1 = buildTestAiProvider(
        'p1',
        baseUrl: 'https://new.example.com/v1',
        modelId: 'm-new',
        header: 'remote',
      );
      final remoteP2 = buildTestAiProvider(
        'p2',
        baseUrl: 'https://p2.example.com/v1',
        header: 'remote2',
      );
      final remoteP4 = buildTestAiProvider(
        'p4',
        baseUrl: 'https://p4-remote.example.com/v1',
        modelId: 'm4-new',
        header: 'remote4',
      );
      await aiA.saveChatConfig(
        AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [remoteP1, remoteP2, remoteP4],
        ),
      );
      await aiA.saveChatProvider(remoteP1, newApiKey: 'remote-p1-key', setActive: true);
      await aiA.saveChatProvider(remoteP2, newApiKey: 'remote-p2-key');
      await aiA.saveChatProvider(remoteP4);
      await aiA.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'img-remote',
        ),
      );

      final serviceA = BackupService(
        store: storeA,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: repoA,
        aiSettingsRepository: aiA,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceA',
      );
      await serviceA.backup(_configOnly());

      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final repoB = BackupConfigRepository(
        store: storeB,
        secretStore: MemoryBackupSecretStore(),
      );
      final secretB = MemoryAiSecretStore();
      final aiB = AiSettingsRepository(store: storeB, secretStore: secretB);
      final localP1 = buildTestAiProvider(
        'p1',
        baseUrl: 'https://old.example.com/v1',
        modelId: 'm-old',
        header: 'local',
      );
      final localP3 = buildTestAiProvider(
        'p3',
        baseUrl: 'https://p3.example.com/v1',
        header: 'local3',
      );
      final localP4 = buildTestAiProvider(
        'p4',
        baseUrl: 'https://p4-local.example.com/v1',
        modelId: 'm4-old',
        header: 'local4',
      );
      await aiB.saveChatConfig(
        AiChatConfig(
          enabled: false,
          activeProviderId: 'p3',
          providers: [localP1, localP3, localP4],
        ),
      );
      await aiB.saveChatProvider(localP1, newApiKey: 'local-p1-key');
      await aiB.saveChatProvider(localP3, newApiKey: 'local-p3-key');
      await aiB.saveChatProvider(localP4, newApiKey: 'local-p4-key');
      await aiB.saveImageConfig(
        const AiImageConfig(
          enabled: true,
          baseUrl: 'https://img.example.com/v1',
          modelId: 'img-local',
        ),
        newApiKey: 'local-img-key',
      );

      final serviceB = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: repoB,
        aiSettingsRepository: aiB,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceB',
      );
      final merged = await serviceB.restore(
        _configOnly(),
        mode: BackupRestoreMode.merge,
      );
      expect(merged.restoredAiSettings, isTrue);
      expect(merged.restoredSettings, isTrue);

      final settings = await aiB.load();
      expect(
        settings.chat.providers.map((p) => p.id).toList(),
        ['p1', 'p3', 'p4', 'p2'],
      );
      final p1 = settings.chat.providers.firstWhere((p) => p.id == 'p1');
      expect(p1.baseUrl, 'https://new.example.com/v1');
      expect(p1.activeModelId, 'm-new');
      expect(p1.compat.customHeaders, {'X-Test': 'remote'});
      expect(p1.modelProfiles['m-new']?.modelId, 'm-new');
      final p4 = settings.chat.providers.firstWhere((p) => p.id == 'p4');
      expect(p4.baseUrl, 'https://p4-remote.example.com/v1');
      expect(settings.chat.activeProviderId, 'p1');
      expect(settings.chat.enabled, isTrue);
      expect(await aiB.readProviderApiKey('p1'), 'remote-p1-key');
      expect(await aiB.readProviderApiKey('p2'), 'remote-p2-key');
      expect(await aiB.readProviderApiKey('p3'), 'local-p3-key');
      // p4 远端地址变化且未携带新密钥，合并时不得沿用本地旧密钥。
      expect(await aiB.readProviderApiKey('p4'), '');
      expect(settings.image.modelId, 'img-remote');
      expect(await aiB.readImageApiKey(), 'local-img-key');

      // 本地持久化设置文件不能出现任何密钥明文。
      final rawRecord = await storeB.readLocalRecord(aiSettingsRecordUri);
      expect(rawRecord, isNotNull);
      final rawText = utf8.decode(rawRecord!);
      for (final secret in [
        'remote-p1-key',
        'remote-p2-key',
        'local-p3-key',
        'local-img-key',
      ]) {
        expect(rawText, isNot(contains(secret)));
      }

      // overwrite 模式：清理远端不存在的供应商 p3 与远端密钥为空的 p4、生图密钥。
      final overwritten = await serviceB.restore(
        _configOnly(),
        mode: BackupRestoreMode.overwrite,
      );
      expect(overwritten.restoredAiSettings, isTrue);
      expect(overwritten.aiProviderCount, 3);
      expect(overwritten.aiKeyCount, 2);
      final afterOverwrite = await aiB.load();
      expect(
        afterOverwrite.chat.providers.map((p) => p.id).toList(),
        ['p1', 'p2', 'p4'],
      );
      expect(await aiB.readProviderApiKey('p1'), 'remote-p1-key');
      expect(await aiB.readProviderApiKey('p2'), 'remote-p2-key');
      expect(await aiB.readProviderApiKey('p3'), isEmpty);
      expect(await aiB.readProviderApiKey('p4'), isEmpty);
      expect(await aiB.readImageApiKey(), isEmpty);
    });

    test('远端 AI 设置对象被篡改时阶段一失败且不污染本地配置与密钥', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final aiA = AiSettingsRepository(
        store: storeA,
        secretStore: MemoryAiSecretStore(),
      );
      final p1 = buildTestAiProvider('p1');
      await aiA.saveChatConfig(
        AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [p1],
        ),
      );
      await aiA.saveChatProvider(p1, newApiKey: 'remote-key', setActive: true);
      final serviceA = BackupService(
        store: storeA,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeA,
          secretStore: MemoryBackupSecretStore(),
        ),
        aiSettingsRepository: aiA,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceA',
      );
      await serviceA.backup(_configOnly());
      final manifest = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      final aiPath = manifest.aiSettingsPath();
      remote.objects[aiPath] = Uint8List.fromList(utf8.encode('{"tampered":1}'));

      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final secretB = MemoryAiSecretStore();
      final aiB = AiSettingsRepository(store: storeB, secretStore: secretB);
      final localP1 = buildTestAiProvider('p1', baseUrl: 'https://local.example.com/v1');
      await aiB.saveChatConfig(
        AiChatConfig(
          enabled: false,
          activeProviderId: 'p1',
          providers: [localP1],
        ),
      );
      await aiB.saveChatProvider(localP1, newApiKey: 'local-key');
      final localBefore = await aiB.load();
      final serviceB = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        aiSettingsRepository: aiB,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceB',
      );
      await expectLater(
        serviceB.restore(_configOnly(), mode: BackupRestoreMode.overwrite),
        throwsA(
          isA<BackupException>().having(
            (error) => error.message,
            'message',
            contains('AI 模型配置'),
          ),
        ),
      );
      final localAfter = await aiB.load();
      expect(localAfter.chat.enabled, localBefore.chat.enabled);
      expect(localAfter.chat.activeProviderId, localBefore.chat.activeProviderId);
      expect(await aiB.readProviderApiKey('p1'), 'local-key');
      expect(await aiB.readImageApiKey(), isEmpty);
    });

    test('旧清单不含 aiSettings 或未注入仓库时保持兼容', () async {
      final remote = MemoryBackupRemoteClient();
      final storeA = AssetStore(cache: MemoryCache());
      addTearDown(storeA.close);
      final repoA = BackupConfigRepository(
        store: storeA,
        secretStore: MemoryBackupSecretStore(),
      );
      await storeA.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.4),
      );
      final serviceANoAi = BackupService(
        store: storeA,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: repoA,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'LegacyA',
      );
      await serviceANoAi.backup(_configOnly());
      final legacyManifest = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      expect(legacyManifest.aiSettings, isNull);

      final storeB = AssetStore(cache: MemoryCache());
      addTearDown(storeB.close);
      final aiB = AiSettingsRepository(
        store: storeB,
        secretStore: MemoryAiSecretStore(),
      );
      final p1 = buildTestAiProvider('p1');
      await aiB.saveChatConfig(
        AiChatConfig(
          enabled: false,
          activeProviderId: 'p1',
          providers: [p1],
        ),
      );
      await aiB.saveChatProvider(p1, newApiKey: 'local-key');
      final serviceB = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        aiSettingsRepository: aiB,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceB',
      );
      final restoreLegacy = await serviceB.restore(
        _configOnly(),
        mode: BackupRestoreMode.overwrite,
      );
      expect(restoreLegacy.restoredSettings, isTrue);
      expect(restoreLegacy.restoredAiSettings, isFalse);
      expect(await aiB.readProviderApiKey('p1'), 'local-key');

      // 远端清单含 AI 设置，但恢复端未注入仓库时跳过 AI 恢复。
      final serviceBWithAi = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        aiSettingsRepository: aiB,
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceB',
      );
      await serviceBWithAi.backup(_configOnly());
      final aiManifest = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      expect(aiManifest.aiSettings, isNotNull);
      final serviceBNoRepo = BackupService(
        store: storeB,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: storeB,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (_) => remote,
        appVersion: '1.5.0+20',
        deviceName: 'DeviceB',
      );
      final restoreNoRepo = await serviceBNoRepo.restore(
        _configOnly(),
        mode: BackupRestoreMode.overwrite,
      );
      expect(restoreNoRepo.restoredAiSettings, isFalse);
      expect(await aiB.readProviderApiKey('p1'), 'local-key');
    });
  });

  group('BackupService 远端旧对象垃圾回收（GC）', () {
    test('连续备份后删除旧对象与未引用素材，保留仍被引用的对象', () async {
      final remote = MemoryBackupRemoteClient();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final editor = MemoryBackupEditorStorage();
      final repo = BackupConfigRepository(
        store: store,
        secretStore: MemoryBackupSecretStore(),
      );
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final provider = buildTestAiProvider('p1', name: '主供应商', modelId: 'm1', modelDisplayName: '模型一');
      await aiRepo.saveChatConfig(
        AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [provider],
        ),
      );
      await aiRepo.saveChatProvider(
        provider,
        newApiKey: 'sk-old',
        setActive: true,
      );
      await store.setPlaybackProgress(
        PlaybackProgress(
          path: 'obt/main/level_main_01-01_beg',
          scriptHash: 'a' * 64,
          checkpoint: PlaybackCheckpoint(cursor: 10, trace: [0, 1, 2]),
          updatedAt: DateTime.utc(2026, 12, 10, 10),
        ),
      );
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.5),
      );
      final asset = EditorAsset.create(
        'bg.png',
        Uint8List.fromList([1, 2, 3, 4]),
        width: 1280,
        height: 720,
      );
      final project = buildTestEditorProject(
        id: '11111111111111111111111111111111',
        title: '罗德岛日常',
        updatedAt: DateTime.utc(2026, 12, 10, 12),
        lineText: '旧台词',
        asset: asset,
      );
      await editor.writeRawDraft(
        id: project.id,
        metadataBytes: project.encodeDraft(),
        assets: {asset.key: asset.bytes},
      );
      final service = BackupService(
        store: store,
        editorStorage: editor,
        configRepository: repo,
        aiSettingsRepository: aiRepo,
        remoteFactory: (_) => remote,
        appVersion: '1.5.1',
        deviceName: 'TestPC',
      );
      final orphanSha = List.filled(64, 'c').join();
      final orphanObject = BackupRemotePaths.object(orphanSha);
      remote.objects[orphanObject] = Uint8List.fromList([1]);

      await service.backup(_allScopeConfig);
      expect(remote.objects.containsKey(orphanObject), isFalse);
      final first = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      final oldAiPath = first.aiSettingsPath();
      final oldSettingsPath = first.playbackSettingsPath();
      final oldMetaPath = first.projectMetaPath(first.projects.single);
      final oldBlobPath = BackupRemotePaths.blob(first.blobs.keys.single);
      final progressPath = first.readingProgressPath();
      expect(remote.objects.containsKey(oldAiPath), isTrue);
      expect(remote.objects.containsKey(oldSettingsPath), isTrue);
      expect(remote.objects.containsKey(oldMetaPath), isTrue);
      expect(remote.objects.containsKey(oldBlobPath), isTrue);

      await aiRepo.saveChatProvider(
        provider,
        newApiKey: 'sk-new',
        setActive: true,
      );
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.7),
      );
      final updatedProject = buildTestEditorProject(
        id: project.id,
        title: '罗德岛日常',
        updatedAt: DateTime.utc(2026, 12, 11, 12),
        lineText: '新台词',
      );
      await editor.writeRawDraft(
        id: updatedProject.id,
        metadataBytes: updatedProject.encodeDraft(),
      );
      await service.backup(_allScopeConfig);
      final second = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      expect(second.blobs, isEmpty);
      expect(second.aiSettings!.sha256, isNot(first.aiSettings!.sha256));
      expect(second.settings!.sha256, isNot(first.settings!.sha256));
      expect(
        second.projects.single.metaSha256,
        isNot(first.projects.single.metaSha256),
      );
      expect(remote.objects.containsKey(oldAiPath), isFalse);
      expect(remote.objects.containsKey(oldSettingsPath), isFalse);
      expect(remote.objects.containsKey(oldMetaPath), isFalse);
      expect(remote.objects.containsKey(oldBlobPath), isFalse);
      expect(remote.objects.containsKey(progressPath), isTrue);
      expect(
        remote.objects.containsKey(second.aiSettingsPath()),
        isTrue,
      );
      expect(
        remote.objects.containsKey(second.playbackSettingsPath()),
        isTrue,
      );
      expect(
        remote.objects.containsKey(
          second.projectMetaPath(second.projects.single),
        ),
        isTrue,
      );
    });


    test('列举失败时用旧清单差集清理，且单条删除失败不导致备份失败', () async {
      final remote = MemoryBackupRemoteClient();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      final repo = BackupConfigRepository(
        store: store,
        secretStore: MemoryBackupSecretStore(),
      );
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final provider = buildTestAiProvider('p1', name: '主供应商', modelId: 'm1', modelDisplayName: '模型一');
      await aiRepo.saveChatConfig(
        AiChatConfig(
          enabled: true,
          activeProviderId: 'p1',
          providers: [provider],
        ),
      );
      await aiRepo.saveChatProvider(
        provider,
        newApiKey: 'sk-old',
        setActive: true,
      );
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.5),
      );
      final service = BackupService(
        store: store,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: repo,
        aiSettingsRepository: aiRepo,
        remoteFactory: (_) => remote,
        appVersion: '1.5.1',
        deviceName: 'TestPC',
      );

      await service.backup(_allScopeConfig);
      final first = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      final oldAiPath = first.aiSettingsPath();
      final oldSettingsPath = first.playbackSettingsPath();

      await aiRepo.saveChatProvider(
        provider,
        newApiKey: 'sk-new',
        setActive: true,
      );
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.8),
      );
      remote.failList = true;
      remote.failDeletePaths.add(oldSettingsPath);

      final result = await service.backup(_allScopeConfig);
      expect(result.toSummaryText(), isNotEmpty);
      expect(remote.objects.containsKey(oldAiPath), isFalse);
      // 删除失败的单条对象保留，但不阻断备份与其他对象清理。
      expect(remote.objects.containsKey(oldSettingsPath), isTrue);
      final second = BackupManifest.decodeBytes(
        remote.objects[BackupRemotePaths.manifest]!,
      );
      expect(second.settings!.sha256, isNot(first.settings!.sha256));
    });

    test('WebDAV 集合 href 不带尾斜杠时，GC 绝不递归删除分片目录且能清理真实孤儿对象', () async {
      // 模拟真实树形 WebDAV：PROPFIND Depth: 1 对集合返回不带尾斜杠的 href，
      // 且 DELETE 集合时会按 RFC 4918 递归清空整棵子树。
      final dirs = <String>{'/dav', '/dav/ArkArchive'};
      final files = <String, Uint8List>{};
      final deletedRequests = <String>[];

      String normDir(String path) {
        final trimmed = path.endsWith('/') && path.length > 1
            ? path.substring(0, path.length - 1)
            : path;
        return trimmed.isEmpty ? '/' : trimmed;
      }

      void putFile(String fullPath, Uint8List bytes) {
        final parts = fullPath.split('/').where((s) => s.isNotEmpty).toList();
        var acc = '';
        for (var i = 0; i < parts.length - 1; i++) {
          acc = '$acc/${parts[i]}';
          dirs.add(acc);
        }
        files[fullPath] = Uint8List.fromList(bytes);
      }

      final orphanSha = 'cc${'9' * 62}';
      final orphanObjectPath = '/dav/ArkArchive/${BackupRemotePaths.object(orphanSha)}';
      putFile(orphanObjectPath, Uint8List.fromList([9, 9, 9]));

      final mockHttp = MockClient((request) async {
        final path = request.url.path;
        final dirKey = normDir(path);
        switch (request.method) {
          case 'MKCOL':
            dirs.add(dirKey);
            return http.Response('', 201);
          case 'HEAD':
            if (files.containsKey(dirKey) || dirs.contains(dirKey)) {
              return http.Response('', 200);
            }
            return http.Response('', 404);
          case 'GET':
            final data = files[dirKey];
            if (data == null) return http.Response('', 404);
            return http.Response.bytes(data, 200);
          case 'PUT':
            putFile(dirKey, request.bodyBytes);
            return http.Response('', 201);
          case 'DELETE':
            deletedRequests.add(dirKey);
            if (dirs.contains(dirKey)) {
              // 模拟 WebDAV DELETE 集合的递归删除行为。
              dirs.removeWhere(
                (d) => d == dirKey || d.startsWith('$dirKey/'),
              );
              files.removeWhere((f, _) => f.startsWith('$dirKey/'));
              return http.Response('', 204);
            }
            if (files.remove(dirKey) != null) {
              return http.Response('', 204);
            }
            return http.Response('', 404);
          case 'PROPFIND':
            if (!dirs.contains(dirKey)) return http.Response('', 404);
            final prefix = '$dirKey/';
            final buffer = StringBuffer(
              '<?xml version="1.0" encoding="utf-8"?>'
              '<d:multistatus xmlns:d="DAV:">'
              '<d:response><d:href>$dirKey</d:href>'
              '<d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>'
              '</d:response>',
            );
            for (final d in dirs) {
              if (!d.startsWith(prefix)) continue;
              final rest = d.substring(prefix.length);
              if (rest.contains('/')) continue;
              // 故意不带尾斜杠。
              buffer.write(
                '<d:response><d:href>$d</d:href>'
                '<d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>'
                '</d:response>',
              );
            }
            for (final f in files.keys) {
              if (!f.startsWith(prefix)) continue;
              final rest = f.substring(prefix.length);
              if (rest.contains('/')) continue;
              buffer.write(
                '<d:response><d:href>$f</d:href>'
                '<d:propstat><d:prop><d:resourcetype/></d:prop></d:propstat>'
                '</d:response>',
              );
            }
            buffer.write('</d:multistatus>');
            return http.Response.bytes(
              utf8.encode(buffer.toString()),
              207,
              headers: {'content-type': 'application/xml; charset=utf-8'},
            );
          default:
            return http.Response('', 405);
        }
      });

      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.6),
      );
      final editor = MemoryBackupEditorStorage();
      final asset = EditorAsset.create(
        'bg.png',
        Uint8List.fromList([11, 22, 33, 44]),
        width: 1280,
        height: 720,
      );
      final project = buildTestEditorProject(
        id: '22222222222222222222222222222222',
        title: '单设备活备份保护',
        updatedAt: DateTime.utc(2026, 12, 15, 12),
        lineText: '测试活对象保留',
        asset: asset,
      );
      await editor.writeRawDraft(
        id: project.id,
        metadataBytes: project.encodeDraft(),
        assets: {asset.key: asset.bytes},
      );

      final service = BackupService(
        store: store,
        editorStorage: editor,
        configRepository: BackupConfigRepository(
          store: store,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (config) => WebDavClient(
          config: config.webdav,
          client: mockHttp,
        ),
        appVersion: '1.5.1',
        deviceName: 'TestPC',
      );

      await service.backup(_allScopeConfig);

      final manifestBytes = files['/dav/ArkArchive/manifest.json'];
      expect(manifestBytes, isNotNull);
      final manifest = BackupManifest.decodeBytes(manifestBytes!);
      // 所有活对象与活素材必须仍在远端，未被误删。
      expect(
        files.containsKey('/dav/ArkArchive/${manifest.playbackSettingsPath()}'),
        isTrue,
      );
      expect(
        files.containsKey(
          '/dav/ArkArchive/${manifest.projectMetaPath(manifest.projects.single)}',
        ),
        isTrue,
      );
      expect(
        files.containsKey(
          '/dav/ArkArchive/${BackupRemotePaths.blob(manifest.blobs.keys.single)}',
        ),
        isTrue,
      );
      // 历史孤儿对象应被清理，且绝未对任何分片目录发起 DELETE。
      expect(files.containsKey(orphanObjectPath), isFalse);
      expect(deletedRequests, [orphanObjectPath]);
    });

    test('远端列举异常返回分片目录路径时，GC 白名单拦截绝不删除目录', () async {
      final remote = MemoryBackupRemoteClient();
      final store = AssetStore(cache: MemoryCache());
      addTearDown(store.close);
      await store.setPlaybackSettings(
        const PlaybackSettings(lightTheme: true, master: 0.5),
      );
      remote.extraListedPaths.addAll([
        'objects/ab',
        'blobs/cd',
        'objects/ab/not-a-sha',
        'objects/cd/ab${'0' * 62}',
      ]);
      final service = BackupService(
        store: store,
        editorStorage: MemoryBackupEditorStorage(),
        configRepository: BackupConfigRepository(
          store: store,
          secretStore: MemoryBackupSecretStore(),
        ),
        remoteFactory: (_) => remote,
        appVersion: '1.5.1',
        deviceName: 'TestPC',
      );

      await service.backup(_allScopeConfig);
      expect(remote.deletedPaths, isEmpty);
    });
  });
}

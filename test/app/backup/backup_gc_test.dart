import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_manifest.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/file_cache.dart';
import 'package:arknights_story_player/story_player/data/playback_progress.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/runtime/playback_checkpoint.dart';

class _MemoryFileCache extends FileCache {
  final Map<Uri, Uint8List> data = {};

  @override
  Future<void> clear({Set<Uri> keep = const {}}) async {
    data.removeWhere((uri, _) => !keep.contains(uri));
  }

  @override
  Future<void> delete(Uri uri, {String? story}) async => data.remove(uri);

  @override
  Future<void> deleteStory(String story) async {}

  @override
  Future<String?> location() async => null;

  @override
  Future<void> openDirectory() async {}

  @override
  Future<Uint8List?> read(
    Uri uri, {
    String? story,
    bool allowShared = true,
  }) async => data[uri];

  @override
  Future<void> setDirectory(String parentPath) async {}

  @override
  Future<int> size() async => 0;

  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async {
    data[uri] = Uint8List.fromList(bytes);
  }
}

class _MemorySecretStore implements BackupSecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _MemoryEditorStorage extends EditorStorage {
  final Map<String, Uint8List> drafts = {};
  final Map<String, Uint8List> positions = {};
  final Map<String, Map<String, Uint8List>> assets = {};

  @override
  Future<int?> storageBytes() async => 0;

  @override
  Future<Uint8List?> readAssetBytes(String id, String assetKey) async =>
      assets[id]?[assetKey];

  @override
  Future<List<EditorRawDraft>> listRawDrafts() async =>
      (await scanRawDrafts()).drafts;

  @override
  Future<EditorDraftScanResult> scanRawDrafts() async {
    final result = <EditorRawDraft>[];
    var skipped = 0;
    for (final entry in drafts.entries) {
      try {
        result.add(
          parseEditorRawDraft(
            entry.value,
            positionBytes: positions[entry.key],
          ),
        );
      } on FormatException {
        skipped++;
      }
    }
    result.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return EditorDraftScanResult(
      drafts: result,
      skippedCorruptedCount: skipped,
    );
  }

  @override
  Future<void> writeRawDraft({
    required String id,
    required Uint8List metadataBytes,
    Uint8List? positionBytes,
    Map<String, Uint8List> assets = const {},
  }) async {
    drafts[id] = Uint8List.fromList(metadataBytes);
    if (positionBytes != null && positionBytes.isNotEmpty) {
      positions[id] = Uint8List.fromList(positionBytes);
    } else {
      positions.remove(id);
    }
    if (assets.isNotEmpty) {
      final bucket = this.assets.putIfAbsent(id, () => {});
      for (final entry in assets.entries) {
        bucket[entry.key] = Uint8List.fromList(entry.value);
      }
    }
  }

  @override
  Future<void> delete(String id) async {
    drafts.remove(id);
    positions.remove(id);
    assets.remove(id);
  }
}

class _MemoryRemoteClient implements BackupRemoteClient {
  final Map<String, Uint8List> objects = {};
  bool failList = false;
  final Set<String> failDeletePaths = {};

  @override
  void close() {}

  @override
  Future<void> delete(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (failDeletePaths.contains(logicalPath)) {
      throw const BackupException('模拟单条删除失败');
    }
    objects.remove(logicalPath);
  }

  @override
  Future<void> ensureDirectory(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {}

  @override
  Future<Uint8List?> get(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async => objects[logicalPath];

  @override
  Future<bool> head(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async => objects.containsKey(logicalPath);

  @override
  Future<List<String>> list(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    if (failList) throw const BackupException('模拟服务端不支持列举');
    final prefix = logicalDirPath.endsWith('/')
        ? logicalDirPath
        : '$logicalDirPath/';
    return objects.keys.where((path) => path.startsWith(prefix)).toList();
  }

  @override
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    objects[logicalPath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {}
}

EditorProject _buildProject({
  required String id,
  required String title,
  required DateTime updatedAt,
  required String lineText,
  EditorAsset? asset,
}) => EditorProject(
  id: id,
  title: title,
  scenes: [
    EditorScene(
      '第一幕',
      [
        StoryBeat('分镜 1', [
          EditCommand('dialogue', {'name': '阿米娅', 'text': lineText}),
        ]),
      ],
    ),
  ],
  assets: asset == null ? const {} : {asset.key: asset},
  updatedAt: updatedAt,
);

AiChatProviderProfile _provider() => const AiChatProviderProfile(
  id: 'p1',
  name: '主供应商',
  baseUrl: 'https://api.example.com/v1',
  activeModelId: 'm1',
  modelProfiles: {
    'm1': AiModelProfile(modelId: 'm1', displayName: '模型一'),
  },
);

const _allScopeConfig = BackupConfig(
  activeProvider: BackupProviderType.webdav,
  webdav: WebDavConfig(
    baseUrl: 'https://dav.example.com/dav',
    username: 'doctor',
    password: 'secret',
  ),
  scope: BackupScope(
    includeConfig: true,
    includeCreations: true,
    includeStoryData: true,
  ),
);

void main() {
  group('备份后自动清理远端旧对象（GC）', () {
    test('连续备份后删除旧对象与未引用素材，保留仍被引用的对象', () async {
      final remote = _MemoryRemoteClient();
      final store = AssetStore(cache: _MemoryFileCache());
      addTearDown(store.close);
      final editor = _MemoryEditorStorage();
      final repo = BackupConfigRepository(
        store: store,
        secretStore: _MemorySecretStore(),
      );
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final provider = _provider();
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
      final project = _buildProject(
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

      await service.backup(_allScopeConfig);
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
      final updatedProject = _buildProject(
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

    test('列举目录可清理历史上遗留的孤儿对象', () async {
      final remote = _MemoryRemoteClient();
      final store = AssetStore(cache: _MemoryFileCache());
      addTearDown(store.close);
      final repo = BackupConfigRepository(
        store: store,
        secretStore: _MemorySecretStore(),
      );
      final orphanSha = List.filled(64, 'c').join();
      final orphanObject = BackupRemotePaths.object(orphanSha);
      final orphanBlob = BackupRemotePaths.blob(orphanSha);
      remote.objects[orphanObject] = Uint8List.fromList([1]);
      remote.objects[orphanBlob] = Uint8List.fromList([2]);
      final service = BackupService(
        store: store,
        editorStorage: _MemoryEditorStorage(),
        configRepository: repo,
        remoteFactory: (_) => remote,
        appVersion: '1.5.1',
        deviceName: 'TestPC',
      );

      await service.backup(_allScopeConfig);
      expect(remote.objects.containsKey(orphanObject), isFalse);
      expect(remote.objects.containsKey(orphanBlob), isFalse);
      expect(remote.objects.containsKey(BackupRemotePaths.manifest), isTrue);
    });

    test('列举失败时用旧清单差集清理，且单条删除失败不导致备份失败', () async {
      final remote = _MemoryRemoteClient();
      final store = AssetStore(cache: _MemoryFileCache());
      addTearDown(store.close);
      final repo = BackupConfigRepository(
        store: store,
        secretStore: _MemorySecretStore(),
      );
      final aiRepo = AiSettingsRepository(
        store: store,
        secretStore: MemoryAiSecretStore(),
      );
      final provider = _provider();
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
        editorStorage: _MemoryEditorStorage(),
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
  });
}

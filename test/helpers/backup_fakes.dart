import 'dart:typed_data';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_remote.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

import 'memory_cache.dart';

class MemoryBackupSecretStore implements BackupSecretStore {
  MemoryBackupSecretStore({this.shouldThrow = false});

  final Map<String, String> values = {};
  bool shouldThrow;

  @override
  Future<void> delete(String key) async {
    if (shouldThrow) throw StateError('secure storage unavailable');
    values.remove(key);
  }

  @override
  Future<String?> read(String key) async {
    if (shouldThrow) throw StateError('secure storage unavailable');
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (shouldThrow) throw StateError('secure storage unavailable');
    values[key] = value;
  }
}

class MemoryBackupEditorStorage extends EditorStorage {
  final Map<String, Uint8List> drafts = {};
  final Map<String, Uint8List> positions = {};
  final Map<String, Map<String, Uint8List>> assets = {};

  @override
  Future<int?> storageBytes() async {
    var total = 0;
    for (final bytes in drafts.values) {
      total += bytes.length;
    }
    for (final map in assets.values) {
      for (final bytes in map.values) {
        total += bytes.length;
      }
    }
    return total;
  }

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

class MemoryBackupRemoteClient implements BackupRemoteClient {
  final Map<String, Uint8List> objects = {};
  final List<String> extraListedPaths = [];
  final List<String> deletedPaths = [];
  final Set<String> failDeletePaths = {};
  int putCount = 0;
  bool failList = false;

  @override
  void close() {}

  @override
  Future<void> delete(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    deletedPaths.add(logicalPath);
    if (failDeletePaths.contains(logicalPath)) {
      throw const BackupException('模拟单条删除失败');
    }
    objects.remove(logicalPath);
  }

  @override
  Future<void> ensureDirectory(
    String logicalDirPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
  }

  @override
  Future<Uint8List?> get(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    return objects[logicalPath];
  }

  @override
  Future<bool> head(
    String logicalPath, {
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    return objects.containsKey(logicalPath);
  }

  @override
  Future<void> put(
    String logicalPath,
    Uint8List bytes, {
    String contentType = 'application/octet-stream',
    BackupCancelToken? cancelToken,
  }) async {
    cancelToken?.throwIfCancelled();
    putCount++;
    objects[logicalPath] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> testConnection({BackupCancelToken? cancelToken}) async {
    cancelToken?.throwIfCancelled();
  }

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
    return [
      ...objects.keys.where((path) => path.startsWith(prefix)),
      ...extraListedPaths.where((path) => path.startsWith(prefix)),
    ];
  }
}

class FailingMemoryCache extends MemoryCache {
  FailingMemoryCache({this.failWrites = false});

  bool failWrites;

  @override
  Future<void> write(Uri uri, Uint8List bytes, {String? story}) async {
    if (failWrites) throw StateError('模拟磁盘写入失败');
    await super.write(uri, bytes, story: story);
  }
}

EditorProject buildTestEditorProject({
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

AiChatProviderProfile buildTestAiProvider(
  String id, {
  String? name,
  String baseUrl = 'https://api.example.com/v1',
  String modelId = 'model-1',
  String? modelDisplayName,
  String header = '',
}) => AiChatProviderProfile(
  id: id,
  name: name ?? id,
  baseUrl: baseUrl,
  activeModelId: modelId,
  modelProfiles: {
    modelId: AiModelProfile(
      modelId: modelId,
      displayName: modelDisplayName ?? '$modelId 配置',
    ),
  },
  compat: ChatApiCompat(
    customHeaders: header.isEmpty ? const {'X-Keep': '1'} : {'X-Test': header},
  ),
);

const allScopeBackupConfig = BackupConfig(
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

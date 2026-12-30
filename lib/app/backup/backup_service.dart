import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;

import 'package:arknights_story_player/app/collections/collections_model.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';

import 'backup_config.dart';
import 'backup_manifest.dart';
import 'backup_remote.dart';
import 's3_client.dart';
import 'webdav_client.dart';

/// 本地待备份数据摘要。
class LocalBackupSummary {
  const LocalBackupSummary({
    required this.checkpointCount,
    required this.completedCount,
    this.favoriteChapterCount = 0,
    this.favoriteCharacterCount = 0,
    this.quoteCount = 0,
    required this.projectCount,
    required this.projectBytes,
    this.skippedCorruptedDrafts = 0,
    this.aiProviderCount = 0,
    this.aiKeyCount = 0,
    this.hasImageAiConfig = false,
  });

  final int checkpointCount;
  final int completedCount;
  final int favoriteChapterCount;
  final int favoriteCharacterCount;
  final int quoteCount;
  final int projectCount;
  final int? projectBytes;
  final int skippedCorruptedDrafts;
  final int aiProviderCount;
  final int aiKeyCount;
  final bool hasImageAiConfig;

  int get collectionTotalCount =>
      favoriteChapterCount + favoriteCharacterCount + quoteCount;
}

/// 备份前与远端清单比对得到的风险预检报告。
class BackupPreflightReport {
  const BackupPreflightReport({
    required this.remoteManifest,
    required this.remoteOnlyProjects,
    required this.localCheckpointCount,
    required this.remoteCheckpointCount,
    required this.localCompletedCount,
    required this.remoteCompletedCount,
    this.localCollectionCount = 0,
    this.remoteCollectionCount = 0,
    required this.skippedCorruptedDrafts,
  });

  final BackupManifest? remoteManifest;

  /// 远端存在但当前设备不存在的作品（继续覆盖将把它们从远端索引移除）。
  final List<BackupProjectEntry> remoteOnlyProjects;
  final int localCheckpointCount;
  final int remoteCheckpointCount;
  final int localCompletedCount;
  final int remoteCompletedCount;
  final int localCollectionCount;
  final int remoteCollectionCount;
  final int skippedCorruptedDrafts;

  bool get remoteHasMoreProgress =>
      remoteCheckpointCount > localCheckpointCount ||
      remoteCompletedCount > localCompletedCount;

  bool get remoteHasMoreCollections =>
      remoteCollectionCount > localCollectionCount;

  bool get hasWarnings =>
      remoteOnlyProjects.isNotEmpty ||
      remoteHasMoreProgress ||
      remoteHasMoreCollections ||
      skippedCorruptedDrafts > 0;
}

/// 备份或恢复执行中的实时进度汇报。
class BackupTaskProgress {
  const BackupTaskProgress({
    required this.stage,
    this.completed = 0,
    this.total = 0,
  });

  final String stage;
  final int completed;
  final int total;

  double? get fraction => total > 0 ? (completed / total).clamp(0.0, 1.0) : null;
}

/// 单次备份任务结果。
class BackupResult {
  const BackupResult({
    required this.completedAt,
    required this.uploadedBlobs,
    required this.reusedBlobs,
    required this.uploadedProjects,
    required this.skippedProjects,
    required this.uploadedBytes,
    required this.checkpointCount,
    required this.completedCount,
    this.includedCollections = false,
    this.collectionTotalCount = 0,
    required this.includedSettings,
    this.skippedCorruptedDrafts = 0,
    this.includedAiSettings = false,
    this.aiProviderCount = 0,
    this.aiKeyCount = 0,
  });

  final DateTime completedAt;
  final int uploadedBlobs;
  final int reusedBlobs;
  final int uploadedProjects;
  final int skippedProjects;
  final int uploadedBytes;
  final int checkpointCount;
  final int completedCount;
  final bool includedCollections;
  final int collectionTotalCount;
  final bool includedSettings;
  final bool includedAiSettings;
  final int aiProviderCount;
  final int aiKeyCount;
  final int skippedCorruptedDrafts;

  String toSummaryText() {
    final parts = <String>[];
    if (checkpointCount > 0 || completedCount > 0) {
      parts.add('进度 $checkpointCount 条 / 已读 $completedCount 篇');
    }
    if (includedCollections && collectionTotalCount > 0) {
      parts.add('收藏与摘录 $collectionTotalCount 条');
    }
    if (uploadedProjects > 0 || skippedProjects > 0) {
      parts.add(
        '作品更新 $uploadedProjects 篇（跳过未变 $skippedProjects 篇，上传素材 $uploadedBlobs 个，复用 $reusedBlobs 个）',
      );
    }
    if (includedSettings) {
      parts.add('含应用偏好');
    }
    if (includedAiSettings) {
      parts.add('AI 配置 $aiProviderCount 个供应商 / $aiKeyCount 个密钥');
    }
    if (skippedCorruptedDrafts > 0) {
      parts.add('已跳过损坏草稿 $skippedCorruptedDrafts 篇');
    }
    return parts.isEmpty ? '备份完成' : parts.join('；');
  }
}

/// 单次恢复任务结果。
class RestoreResult {
  const RestoreResult({
    required this.completedAt,
    required this.restoredProgress,
    required this.checkpointCount,
    required this.completedCount,
    this.restoredCollections = false,
    this.collectionTotalCount = 0,
    required this.restoredSettings,
    required this.addedProjects,
    required this.updatedProjects,
    required this.skippedProjects,
    required this.conflictCopies,
    required this.deletedProjects,
    this.restoredAiSettings = false,
    this.aiProviderCount = 0,
    this.aiKeyCount = 0,
  });

  final DateTime completedAt;
  final bool restoredProgress;
  final int checkpointCount;
  final int completedCount;
  final bool restoredCollections;
  final int collectionTotalCount;
  final bool restoredSettings;
  final int addedProjects;
  final int updatedProjects;
  final int skippedProjects;
  final int conflictCopies;
  final int deletedProjects;
  final bool restoredAiSettings;
  final int aiProviderCount;
  final int aiKeyCount;

  String toSummaryText() {
    final parts = <String>[];
    if (restoredProgress) {
      parts.add('进度 $checkpointCount 条 / 已读 $completedCount 篇');
    }
    if (restoredCollections) {
      parts.add('收藏与摘录 $collectionTotalCount 条');
    }
    if (addedProjects > 0 ||
        updatedProjects > 0 ||
        skippedProjects > 0 ||
        conflictCopies > 0 ||
        deletedProjects > 0) {
      final detail = <String>[
        if (addedProjects > 0) '新增 $addedProjects',
        if (updatedProjects > 0) '更新 $updatedProjects',
        if (conflictCopies > 0) '冲突副本 $conflictCopies',
        if (skippedProjects > 0) '未变 $skippedProjects',
        if (deletedProjects > 0) '移除 $deletedProjects',
      ].join('、');
      parts.add('作品（$detail）');
    }
    if (restoredSettings) {
      parts.add('已恢复应用偏好');
    }
    if (restoredAiSettings) {
      parts.add('AI 配置 $aiProviderCount 个供应商 / $aiKeyCount 个密钥');
    }
    return parts.isEmpty ? '远端无需要恢复的新增数据' : parts.join('；');
  }
}

/// 远程备份与恢复编排服务。
class BackupService {
  BackupService({
    required this.store,
    required this.editorStorage,
    required this.configRepository,
    this.collectionsStore,
    BackupRemoteClient Function(BackupConfig config)? remoteFactory,
    this.appVersion = '',
    this.appVersionProvider,
    String? deviceName,
    DateTime Function()? clock,
    this.aiSettingsRepository,
  }) : _remoteFactory = remoteFactory ?? _defaultRemoteFactory,
       _deviceName = deviceName ?? _defaultDeviceName(),
       _clock = clock ?? DateTime.now;

  static const _maxBlobConcurrency = 3;

  final AssetStore store;
  final EditorStorage editorStorage;
  final BackupConfigRepository configRepository;
  final CollectionsStore? collectionsStore;
  final AiSettingsRepository? aiSettingsRepository;
  final BackupRemoteClient Function(BackupConfig config) _remoteFactory;
  final String appVersion;
  final String Function()? appVersionProvider;
  final String _deviceName;
  final DateTime Function() _clock;

  String get _currentAppVersion => appVersionProvider?.call() ?? appVersion;

  static BackupRemoteClient _defaultRemoteFactory(BackupConfig config) =>
      switch (config.activeProvider) {
        BackupProviderType.webdav => WebDavClient(config: config.webdav),
        BackupProviderType.s3 => S3Client(config: config.s3),
      };

  static String _defaultDeviceName() {
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => 'Android',
      TargetPlatform.iOS => 'iOS',
      TargetPlatform.windows => 'Windows',
      TargetPlatform.macOS => 'macOS',
      TargetPlatform.linux => 'Linux',
      TargetPlatform.fuchsia => 'Fuchsia',
    };
  }

  /// 读取本地待备份数据摘要。
  Future<LocalBackupSummary> inspectLocalSummary() async {
    final scan = await editorStorage.scanRawDrafts();
    int? bytes;
    try {
      bytes = await editorStorage.storageBytes();
    } catch (_) {
      bytes = null;
    }
    final collections = collectionsStore?.snapshot ?? UserCollections.empty;
    var aiProviderCount = 0;
    var aiKeyCount = 0;
    var hasImageAiConfig = false;
    final aiRepository = aiSettingsRepository;
    if (aiRepository != null) {
      try {
        final snapshot = await aiRepository.exportSnapshot();
        aiProviderCount = snapshot.settings.chat.effectiveProviders.length;
        aiKeyCount =
            snapshot.providerApiKeys.values.where((key) => key.isNotEmpty).length +
            (snapshot.imageApiKey.isNotEmpty ? 1 : 0);
        hasImageAiConfig = snapshot.settings.image.baseUrl.trim().isNotEmpty;
      } catch (_) {
        // 安全存储读取异常时仍展示其余本地摘要，不阻断概览。
      }
    }
    return LocalBackupSummary(
      checkpointCount: store.playbackProgresses.length,
      completedCount: store.completedStories.length,
      favoriteChapterCount: collections.chapters.length,
      favoriteCharacterCount: collections.characters.length,
      quoteCount: collections.quotes.length,
      projectCount: scan.drafts.length,
      projectBytes: bytes,
      skippedCorruptedDrafts: scan.skippedCorruptedCount,
      aiProviderCount: aiProviderCount,
      aiKeyCount: aiKeyCount,
      hasImageAiConfig: hasImageAiConfig,
    );
  }

  /// 备份前拉取远端清单并与本地数据比对，识别可能覆盖他机数据或遗漏损坏草稿的风险。
  Future<BackupPreflightReport> inspectBackupPlan(
    BackupConfig config, {
    BackupCancelToken? cancelToken,
  }) async {
    final validation = config.validateActiveProvider();
    if (validation != null) throw BackupException(validation);
    if (!config.scope.hasAny) {
      throw const BackupException('请至少勾选一项要备份的内容');
    }
    final remoteManifest = await fetchRemoteManifest(
      config,
      cancelToken: cancelToken,
    );
    var skippedCorrupted = 0;
    final remoteOnlyProjects = <BackupProjectEntry>[];
    if (config.scope.includeCreations) {
      final scan = await editorStorage.scanRawDrafts();
      skippedCorrupted = scan.skippedCorruptedCount;
      if (remoteManifest != null) {
        final localIds = {for (final d in scan.drafts) d.id};
        for (final entry in remoteManifest.projects) {
          if (!localIds.contains(entry.id)) {
            remoteOnlyProjects.add(entry);
          }
        }
      }
    }
    final localCheckpoints = store.playbackProgresses.length;
    final localCompleted = store.completedStories.length;
    final remoteCheckpoints =
        config.scope.includeStoryData
        ? (remoteManifest?.progress?.checkpointCount ?? 0)
        : 0;
    final remoteCompleted =
        config.scope.includeStoryData
        ? (remoteManifest?.progress?.completedCount ?? 0)
        : 0;
    final localCollectionCount =
        collectionsStore?.snapshot.totalCount ?? 0;
    final remoteCollectionCount =
        config.scope.includeStoryData && collectionsStore != null
        ? (remoteManifest?.collections?.totalCount ?? 0)
        : 0;
    return BackupPreflightReport(
      remoteManifest: remoteManifest,
      remoteOnlyProjects: List.unmodifiable(remoteOnlyProjects),
      localCheckpointCount: localCheckpoints,
      remoteCheckpointCount: remoteCheckpoints,
      localCompletedCount: localCompleted,
      remoteCompletedCount: remoteCompleted,
      localCollectionCount: localCollectionCount,
      remoteCollectionCount: remoteCollectionCount,
      skippedCorruptedDrafts: skippedCorrupted,
    );
  }

  /// 测试当前启用协议的连通性与凭据。
  Future<void> testConnection(
    BackupConfig config, {
    BackupCancelToken? cancelToken,
  }) async {
    final validation = config.validateActiveProvider();
    if (validation != null) throw BackupException(validation);
    final remote = _remoteFactory(config);
    try {
      await remote.testConnection(cancelToken: cancelToken);
    } finally {
      remote.close();
    }
  }

  /// 读取远端备份清单；远端尚无备份时返回 null。
  Future<BackupManifest?> fetchRemoteManifest(
    BackupConfig config, {
    BackupCancelToken? cancelToken,
  }) async {
    final validation = config.validateActiveProvider();
    if (validation != null) throw BackupException(validation);
    final remote = _remoteFactory(config);
    try {
      final bytes = await remote.get(
        BackupRemotePaths.manifest,
        cancelToken: cancelToken,
      );
      if (bytes == null) return null;
      try {
        return BackupManifest.decodeBytes(bytes);
      } on FormatException catch (e) {
        throw BackupException(e.message);
      }
    } finally {
      remote.close();
    }
  }

  /// 将所选范围的本地数据增量上传到远端。
  Future<BackupResult> backup(
    BackupConfig config, {
    BackupCancelToken? cancelToken,
    void Function(BackupTaskProgress progress)? onProgress,
  }) async {
    final validation = config.validateActiveProvider();
    if (validation != null) throw BackupException(validation);
    if (!config.scope.hasAny) {
      throw const BackupException('请至少勾选一项要备份的内容');
    }

    final remote = _remoteFactory(config);
    try {
      onProgress?.call(const BackupTaskProgress(stage: '正在连接并读取远端清单…'));
      await remote.ensureDirectory('', cancelToken: cancelToken);
      BackupManifest? previous;
      final prevBytes = await remote.get(
        BackupRemotePaths.manifest,
        cancelToken: cancelToken,
      );
      if (prevBytes != null) {
        try {
          previous = BackupManifest.decodeBytes(prevBytes);
        } on FormatException catch (e) {
          throw BackupException(e.message);
        }
      }

      var uploadedBytes = 0;
      var uploadedBlobs = 0;
      var reusedBlobs = 0;
      var uploadedProjects = 0;
      var skippedProjects = 0;

      // 1. 阅读进度（内容寻址写入，不覆盖旧快照引用的对象）
      var nextProgress = previous?.progress;
      var checkpointCount = 0;
      var completedCount = 0;
      if (config.scope.includeStoryData) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在准备阅读进度…'));
        final snapshot = ReadingProgressSnapshot(
          progresses: Map.of(store.playbackProgresses),
          completed: Set.of(store.completedStories),
        );
        checkpointCount = snapshot.progresses.length;
        completedCount = snapshot.completed.length;
        final bytes = snapshot.encodeBytes();
        final digest = sha256.convert(bytes).toString();
        final needsUpload =
            previous == null || previous.progress?.sha256 != digest;
        if (needsUpload) {
          uploadedBytes += await _putContentAddressedObject(
            remote,
            digest,
            bytes,
            contentType: 'application/json',
            cancelToken: cancelToken,
          );
        }
        nextProgress = BackupProgressSummary(
          sha256: digest,
          checkpointCount: checkpointCount,
          completedCount: completedCount,
        );
      }

      // 1.5 个人收藏与台词摘录（内容寻址写入）
      var nextCollections = previous?.collections;
      var includedCollections = false;
      var collectionTotalCount = 0;
      if (config.scope.includeStoryData && collectionsStore != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在同步个人收藏与台词摘录…'));
        final snapshot = collectionsStore!.snapshot;
        includedCollections = true;
        collectionTotalCount = snapshot.totalCount;
        final bytes = snapshot.encodeBytes();
        final digest = sha256.convert(bytes).toString();
        final needsUpload =
            previous == null || previous.collections?.sha256 != digest;
        if (needsUpload) {
          uploadedBytes += await _putContentAddressedObject(
            remote,
            digest,
            bytes,
            contentType: 'application/json',
            cancelToken: cancelToken,
          );
        }
        nextCollections = BackupCollectionsSummary(
          sha256: digest,
          chapterCount: snapshot.chapters.length,
          characterCount: snapshot.characters.length,
          quoteCount: snapshot.quotes.length,
        );
      }

      // 2. 应用偏好（可选，内容寻址写入）
      var nextSettings = previous?.settings;
      if (config.scope.includeConfig) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在同步应用偏好…'));
        final bytes = Uint8List.fromList(
          utf8.encode(jsonEncode(store.playbackSettings.toJson())),
        );
        final digest = sha256.convert(bytes).toString();
        final needsUpload =
            previous == null || previous.settings?.sha256 != digest;
        if (needsUpload) {
          uploadedBytes += await _putContentAddressedObject(
            remote,
            digest,
            bytes,
            contentType: 'application/json',
            cancelToken: cancelToken,
          );
        }
        nextSettings = BackupSettingsSummary(sha256: digest);
      }
      // 2.5 AI 模型配置与 API Key（内容寻址写入）
      var nextAiSettings = previous?.aiSettings;
      var includedAiSettings = false;
      var aiProviderCount = 0;
      var aiKeyCount = 0;
      if (config.scope.includeConfig && aiSettingsRepository != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在同步 AI 模型配置…'));
        final snapshot = await aiSettingsRepository!.exportSnapshot();
        includedAiSettings = true;
        aiProviderCount = snapshot.settings.chat.effectiveProviders.length;
        aiKeyCount =
            snapshot.providerApiKeys.values
                .where((key) => key.isNotEmpty)
                .length +
            (snapshot.imageApiKey.isNotEmpty ? 1 : 0);
        final aiSnapshot = AiSettingsSnapshot(
          settings: snapshot.settings,
          providerApiKeys: snapshot.providerApiKeys,
          imageApiKey: snapshot.imageApiKey,
        );
        final bytes = aiSnapshot.encodeBytes();
        final digest = sha256.convert(bytes).toString();
        final needsUpload =
            previous == null || previous.aiSettings?.sha256 != digest;
        if (needsUpload) {
          uploadedBytes += await _putContentAddressedObject(
            remote,
            digest,
            bytes,
            contentType: 'application/json',
            cancelToken: cancelToken,
          );
        }
        nextAiSettings = BackupAiSettingsSummary(
          sha256: digest,
          providerCount: aiProviderCount,
          keyCount: aiKeyCount,
          hasImageConfig: snapshot.settings.image.baseUrl.trim().isNotEmpty,
        );
      }

      // 3. 创作作品与去重素材
      var nextProjects = previous?.projects ?? const <BackupProjectEntry>[];
      final nextBlobs = Map<String, int>.of(previous?.blobs ?? const {});
      var skippedCorruptedDrafts = 0;
      if (config.scope.includeCreations) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在扫描本地创作草稿…'));
        final scan = await editorStorage.scanRawDrafts();
        final drafts = scan.drafts;
        skippedCorruptedDrafts = scan.skippedCorruptedCount;
        final previousById = {
          for (final entry in previous?.projects ?? const <BackupProjectEntry>[])
            entry.id: entry,
        };

        // 收集所有待上传的唯一 blob（按 sha256 去重）。
        final pendingBlobs = <String, (EditorRawDraft, String)>{};
        final countedReused = <String>{};
        for (final draft in drafts) {
          for (final entry in draft.assetDigests.entries) {
            final assetKey = entry.key;
            final blobSha = entry.value;
            if (nextBlobs.containsKey(blobSha)) {
              countedReused.add(blobSha);
            } else {
              pendingBlobs.putIfAbsent(blobSha, () => (draft, assetKey));
            }
          }
        }
        reusedBlobs = countedReused.length;

        // 并发受控地上传缺失素材，避免触发 WebDAV 限流。
        if (pendingBlobs.isNotEmpty) {
          final entries = pendingBlobs.entries.toList();
          var doneBlobs = 0;
          onProgress?.call(
            BackupTaskProgress(
              stage: '正在上传创作素材（0/${entries.length}）…',
              completed: 0,
              total: entries.length,
            ),
          );
          await _runBounded(entries, _maxBlobConcurrency, (item) async {
            cancelToken?.throwIfCancelled();
            final blobSha = item.key;
            final (draft, assetKey) = item.value;
            final bytes =
                draft.inlineBlobs[assetKey] ??
                await editorStorage.readAssetBytes(draft.id, assetKey);
            if (bytes == null) {
              throw BackupException(
                '作品「${draft.title}」缺少本地素材文件（$assetKey），无法完成备份',
              );
            }
            final actualSha = sha256.convert(bytes).toString();
            if (actualSha != blobSha) {
              throw BackupException(
                '作品「${draft.title}」的素材校验失败（$assetKey），请检查本地文件完整性',
              );
            }
            final remotePath = BackupRemotePaths.blob(blobSha);
            final exists = await remote.head(
              remotePath,
              cancelToken: cancelToken,
            );
            if (!exists) {
              await remote.put(
                remotePath,
                bytes,
                contentType: 'application/octet-stream',
                cancelToken: cancelToken,
              );
              uploadedBytes += bytes.length;
              uploadedBlobs++;
            } else {
              reusedBlobs++;
            }
            nextBlobs[blobSha] = bytes.length;
            doneBlobs++;
            onProgress?.call(
              BackupTaskProgress(
                stage: '正在上传创作素材（$doneBlobs/${entries.length}）…',
                completed: doneBlobs,
                total: entries.length,
              ),
            );
          });
        }

        // 上传变更的作品结构 JSON 与游标。
        final builtProjects = <BackupProjectEntry>[];
        for (var i = 0; i < drafts.length; i++) {
          cancelToken?.throwIfCancelled();
          final draft = drafts[i];
          onProgress?.call(
            BackupTaskProgress(
              stage: '正在同步作品结构（${i + 1}/${drafts.length}）…',
              completed: i + 1,
              total: drafts.length,
            ),
          );
          final metaSha = sha256.convert(draft.metadataBytes).toString();
          final posBytes = draft.positionBytes;
          final posSha = posBytes != null && posBytes.isNotEmpty
              ? sha256.convert(posBytes).toString()
              : null;
          final prevEntry = previousById[draft.id];
          final metaChanged =
              prevEntry == null || prevEntry.metaSha256 != metaSha;
          final posChanged = prevEntry?.positionSha256 != posSha;

          if (metaChanged) {
            uploadedBytes += await _putContentAddressedObject(
              remote,
              metaSha,
              draft.metadataBytes,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
          }
          if (posChanged && posBytes != null && posBytes.isNotEmpty) {
            uploadedBytes += await _putContentAddressedObject(
              remote,
              posSha!,
              posBytes,
              contentType: 'application/json',
              cancelToken: cancelToken,
            );
          }
          if (metaChanged || posChanged) {
            uploadedProjects++;
          } else {
            skippedProjects++;
          }

          var totalBytes = draft.metadataBytes.length + (posBytes?.length ?? 0);
          for (final blobSha in draft.assetDigests.values.toSet()) {
            totalBytes += nextBlobs[blobSha] ?? 0;
          }
          builtProjects.add(
            BackupProjectEntry(
              id: draft.id,
              title: draft.title,
              updatedAt: draft.updatedAt,
              metaSha256: metaSha,
              positionSha256: posSha,
              assets: draft.assetDigests,
              totalBytes: totalBytes,
            ),
          );
        }
        nextProjects = builtProjects;
      }

      // 仅保留被当前作品引用的素材索引，避免已删除或替换的素材遗留为僵尸条目。
      final referencedBlobs = <String>{
        for (final project in nextProjects)
          for (final blobSha in project.assets.values) blobSha,
      };
      nextBlobs.removeWhere((sha, _) => !referencedBlobs.contains(sha));

      // 4. 最后提交 manifest.json 作为唯一原子快照点。
      cancelToken?.throwIfCancelled();
      onProgress?.call(const BackupTaskProgress(stage: '正在提交远端备份清单…'));
      final completedAt = _clock().toUtc();
      final manifest = BackupManifest(
        appVersion: _currentAppVersion,
        updatedAt: completedAt,
        deviceName: _deviceName,
        progress: nextProgress,
        collections: nextCollections,
        settings: nextSettings,
        aiSettings: nextAiSettings,
        projects: nextProjects,
        blobs: nextBlobs,
      );
      final manifestBytes = manifest.encodeBytes();
      await remote.put(
        BackupRemotePaths.manifest,
        manifestBytes,
        contentType: 'application/json',
        cancelToken: cancelToken,
      );
      uploadedBytes += manifestBytes.length;

      // 5. 清单已提交后再清理未被引用的远端旧对象，清理阶段错误不影响备份结果。
      onProgress?.call(const BackupTaskProgress(stage: '正在清理远端旧备份对象…'));
      await _cleanupStaleRemoteObjects(
        remote,
        manifest: manifest,
        previous: previous,
        cancelToken: cancelToken,
      );

      final result = BackupResult(
        completedAt: completedAt,
        uploadedBlobs: uploadedBlobs,
        reusedBlobs: reusedBlobs,
        uploadedProjects: uploadedProjects,
        skippedProjects: skippedProjects,
        uploadedBytes: uploadedBytes,
        checkpointCount: checkpointCount,
        completedCount: completedCount,
        includedCollections: includedCollections,
        collectionTotalCount: collectionTotalCount,
        includedSettings: config.scope.includeConfig,
        includedAiSettings: includedAiSettings,
        aiProviderCount: aiProviderCount,
        aiKeyCount: aiKeyCount,
        skippedCorruptedDrafts: skippedCorruptedDrafts,
      );
      await _safeSaveLastRecord(
        BackupLastRecord(
          action: 'backup',
          provider: config.activeProvider,
          at: completedAt,
          success: true,
          summary: result.toSummaryText(),
        ),
      );
      return result;
    } catch (error) {
      if (error is! BackupException || !error.isCancelled) {
        await _safeSaveLastRecord(
          BackupLastRecord(
            action: 'backup',
            provider: config.activeProvider,
            at: _clock().toUtc(),
            success: false,
            summary: '$error',
          ),
        );
      }
      rethrow;
    } finally {
      remote.close();
    }
  }

  /// 从远端恢复所选范围的数据。
  Future<RestoreResult> restore(
    BackupConfig config, {
    required BackupRestoreMode mode,
    BackupManifest? prefetchedManifest,
    BackupCancelToken? cancelToken,
    void Function(BackupTaskProgress progress)? onProgress,
  }) async {
    final validation = config.validateActiveProvider();
    if (validation != null) throw BackupException(validation);
    if (!config.scope.hasAny) {
      throw const BackupException('请至少勾选一项要恢复的内容');
    }

    final remote = _remoteFactory(config);
    try {
      onProgress?.call(const BackupTaskProgress(stage: '正在读取远端备份清单…'));
      final manifest =
          prefetchedManifest ??
          await () async {
            final bytes = await remote.get(
              BackupRemotePaths.manifest,
              cancelToken: cancelToken,
            );
            if (bytes == null) {
              throw const BackupException('远端尚未找到备份记录');
            }
            try {
              return BackupManifest.decodeBytes(bytes);
            } on FormatException catch (e) {
              throw BackupException(e.message);
            }
          }();

      // ===== 阶段一：全量下载与完整性校验（此阶段不修改任何本地持久化数据） =====
      ReadingProgressSnapshot? plannedProgress;
      if (config.scope.includeStoryData && manifest.progress != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在下载并校验阅读进度…'));
        final bytes = await remote.get(
          manifest.readingProgressPath(),
          cancelToken: cancelToken,
        );
        if (bytes == null) {
          throw const BackupException('远端缺少阅读进度文件，请重新备份后再试');
        }
        final actualSha = sha256.convert(bytes).toString();
        if (actualSha != manifest.progress!.sha256) {
          throw const BackupException('远端阅读进度校验失败，文件可能已损坏');
        }
        final remoteSnapshot = ReadingProgressSnapshot.decodeBytes(bytes);
        final localSnapshot = ReadingProgressSnapshot(
          progresses: Map.of(store.playbackProgresses),
          completed: Set.of(store.completedStories),
        );
        plannedProgress = mergeReadingProgress(
          local: localSnapshot,
          remote: remoteSnapshot,
          mode: mode,
        );
      }

      UserCollections? plannedCollections;
      if (config.scope.includeStoryData &&
          collectionsStore != null &&
          manifest.collections != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在下载并校验个人收藏与摘录…'));
        final bytes = await remote.get(
          manifest.collectionsPath(),
          cancelToken: cancelToken,
        );
        if (bytes == null) {
          throw const BackupException('远端缺少个人收藏文件，请重新备份后再试');
        }
        final actualSha = sha256.convert(bytes).toString();
        if (actualSha != manifest.collections!.sha256) {
          throw const BackupException('远端个人收藏校验失败，文件可能已损坏');
        }
        final remoteCollections = UserCollections.decodeBytes(bytes);
        plannedCollections = mergeUserCollections(
          local: collectionsStore!.snapshot,
          remote: remoteCollections,
          overwrite: mode == BackupRestoreMode.overwrite,
        );
      }

      PlaybackSettings? plannedSettings;
      if (config.scope.includeConfig && manifest.settings != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在下载并校验应用偏好…'));
        final bytes = await remote.get(
          manifest.playbackSettingsPath(),
          cancelToken: cancelToken,
        );
        if (bytes == null) {
          throw const BackupException('远端缺少应用偏好文件');
        }
        final actualSha = sha256.convert(bytes).toString();
        if (actualSha != manifest.settings!.sha256) {
          throw const BackupException('远端应用偏好校验失败，文件可能已损坏');
        }
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is! Map<String, dynamic>) {
          throw const BackupException('远端应用偏好格式无效');
        }
        plannedSettings = PlaybackSettings.fromJson(decoded);
      }
      AiSettingsSnapshot? plannedAiSettings;
      if (config.scope.includeConfig &&
          manifest.aiSettings != null &&
          aiSettingsRepository != null) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在下载并校验 AI 模型配置…'));
        final bytes = await remote.get(
          manifest.aiSettingsPath(),
          cancelToken: cancelToken,
        );
        if (bytes == null) {
          throw const BackupException('远端缺少 AI 模型配置文件，请重新备份后再试');
        }
        final actualSha = sha256.convert(bytes).toString();
        if (actualSha != manifest.aiSettings!.sha256) {
          throw const BackupException('远端 AI 模型配置校验失败，文件可能已损坏');
        }
        try {
          plannedAiSettings = AiSettingsSnapshot.decodeBytes(bytes);
        } on FormatException catch (e) {
          throw BackupException(e.message);
        }
      }

      var addedProjects = 0;
      var updatedProjects = 0;
      var skippedProjects = 0;
      var conflictCopies = 0;
      var deletedProjects = 0;

      final plannedWrites = <_PlannedDraftWrite>[];
      final plannedDeletes = <String>[];

      if (config.scope.includeCreations) {
        cancelToken?.throwIfCancelled();
        onProgress?.call(const BackupTaskProgress(stage: '正在比对本地创作草稿…'));
        final localDrafts = await editorStorage.listRawDrafts();
        final localById = {for (final d in localDrafts) d.id: d};
        final downloadedBlobs = <String, Uint8List>{};

        Future<Map<String, Uint8List>> loadRemoteProjectAssets(
          BackupProjectEntry entry,
          EditorRawDraft? localHint,
        ) async {
          final result = <String, Uint8List>{};
          final missing = <String, String>{};
          for (final assetEntry in entry.assets.entries) {
            final assetKey = assetEntry.key;
            final blobSha = assetEntry.value;
            final cached = downloadedBlobs[blobSha];
            if (cached != null) {
              result[assetKey] = cached;
              continue;
            }
            // 若本地同作品已有相同哈希的素材，直接复用免下载。
            if (localHint != null && localHint.assetDigests[assetKey] == blobSha) {
              final localBytes =
                  localHint.inlineBlobs[assetKey] ??
                  await editorStorage.readAssetBytes(localHint.id, assetKey);
              if (localBytes != null &&
                  sha256.convert(localBytes).toString() == blobSha) {
                downloadedBlobs[blobSha] = localBytes;
                result[assetKey] = localBytes;
                continue;
              }
            }
            missing[assetKey] = blobSha;
          }
          if (missing.isNotEmpty) {
            final uniqueShas = missing.values.toSet().toList();
            await _runBounded(uniqueShas, _maxBlobConcurrency, (blobSha) async {
              cancelToken?.throwIfCancelled();
              if (downloadedBlobs.containsKey(blobSha)) return;
              final bytes = await remote.get(
                BackupRemotePaths.blob(blobSha),
                cancelToken: cancelToken,
              );
              if (bytes == null) {
                throw BackupException('远端缺少素材数据块（$blobSha），无法恢复作品「${entry.title}」');
              }
              if (sha256.convert(bytes).toString() != blobSha) {
                throw BackupException('远端素材校验失败（$blobSha），作品「${entry.title}」可能已损坏');
              }
              downloadedBlobs[blobSha] = bytes;
            });
            for (final assetEntry in missing.entries) {
              result[assetEntry.key] = downloadedBlobs[assetEntry.value]!;
            }
          }
          return result;
        }

        Future<Map<String, Uint8List>> loadLocalDraftAssets(
          EditorRawDraft draft,
        ) async {
          final result = <String, Uint8List>{};
          for (final assetKey in draft.assetDigests.keys) {
            final bytes =
                draft.inlineBlobs[assetKey] ??
                await editorStorage.readAssetBytes(draft.id, assetKey);
            if (bytes != null) {
              result[assetKey] = bytes;
            }
          }
          return result;
        }

        final remoteProjects = manifest.projects;
        for (var i = 0; i < remoteProjects.length; i++) {
          cancelToken?.throwIfCancelled();
          final entry = remoteProjects[i];
          final local = localById[entry.id];
          final action = planProjectRestoreAction(
            remote: entry,
            local: local,
            mode: mode,
          );
          onProgress?.call(
            BackupTaskProgress(
              stage: '正在下载并校验作品「${entry.title}」（${i + 1}/${remoteProjects.length}）…',
              completed: i + 1,
              total: remoteProjects.length,
            ),
          );
          if (action == ProjectRestoreAction.skipIdentical) {
            skippedProjects++;
            continue;
          }

          final remoteMetaBytes = await remote.get(
            manifest.projectMetaPath(entry),
            cancelToken: cancelToken,
          );
          if (remoteMetaBytes == null) {
            throw BackupException('远端缺少作品结构文件（${entry.title}）');
          }
          if (sha256.convert(remoteMetaBytes).toString() != entry.metaSha256) {
            throw BackupException('远端作品「${entry.title}」校验失败，文件可能已损坏');
          }
          Uint8List? remotePosBytes;
          if (entry.positionSha256 != null) {
            remotePosBytes = await remote.get(
              manifest.projectPositionPath(entry),
              cancelToken: cancelToken,
            );
            if (remotePosBytes == null) {
              throw BackupException('远端缺少作品游标文件（${entry.title}）');
            }
            if (sha256.convert(remotePosBytes).toString() !=
                entry.positionSha256) {
              throw BackupException('远端作品「${entry.title}」游标校验失败，文件可能已损坏');
            }
          }
          final remoteAssets = await loadRemoteProjectAssets(entry, local);

          switch (action) {
            case ProjectRestoreAction.downloadNew:
              plannedWrites.add(
                _PlannedDraftWrite(
                  id: entry.id,
                  metadataBytes: remoteMetaBytes,
                  positionBytes: remotePosBytes,
                  assets: remoteAssets,
                ),
              );
              addedProjects++;
            case ProjectRestoreAction.overwriteLocal:
              plannedWrites.add(
                _PlannedDraftWrite(
                  id: entry.id,
                  metadataBytes: remoteMetaBytes,
                  positionBytes: remotePosBytes,
                  assets: remoteAssets,
                ),
              );
              updatedProjects++;
            case ProjectRestoreAction.remoteNewerSaveLocalCopy:
              final copyId = newProjectId();
              final copyTitle = buildConflictCopyTitle(
                local!.title,
                local.updatedAt,
              );
              final copyMeta = rewriteRawDraftAsCopy(
                local.metadataBytes,
                newId: copyId,
                newTitle: copyTitle,
                updatedAt: local.updatedAt,
              );
              final localAssets = await loadLocalDraftAssets(local);
              plannedWrites.add(
                _PlannedDraftWrite(
                  id: copyId,
                  metadataBytes: copyMeta,
                  positionBytes: local.positionBytes,
                  assets: localAssets,
                ),
              );
              plannedWrites.add(
                _PlannedDraftWrite(
                  id: entry.id,
                  metadataBytes: remoteMetaBytes,
                  positionBytes: remotePosBytes,
                  assets: remoteAssets,
                ),
              );
              updatedProjects++;
              conflictCopies++;
            case ProjectRestoreAction.localNewerSaveRemoteCopy:
              final copyId = newProjectId();
              final copyTitle = buildConflictCopyTitle(
                entry.title,
                entry.updatedAt,
              );
              final copyMeta = rewriteRawDraftAsCopy(
                remoteMetaBytes,
                newId: copyId,
                newTitle: copyTitle,
                updatedAt: entry.updatedAt,
              );
              plannedWrites.add(
                _PlannedDraftWrite(
                  id: copyId,
                  metadataBytes: copyMeta,
                  positionBytes: remotePosBytes,
                  assets: remoteAssets,
                ),
              );
              conflictCopies++;
            case ProjectRestoreAction.skipIdentical:
              break;
          }
        }

        if (mode == BackupRestoreMode.overwrite) {
          final remoteIds = {for (final entry in remoteProjects) entry.id};
          for (final local in localDrafts) {
            if (!remoteIds.contains(local.id)) {
              plannedDeletes.add(local.id);
              deletedProjects++;
            }
          }
        }
      }

      // ===== 阶段二：全部校验通过后统一写入本地，避免网络/校验失败留下半恢复态 =====
      cancelToken?.throwIfCancelled();
      onProgress?.call(const BackupTaskProgress(stage: '正在应用已校验的恢复数据…'));
      var appliedAny = false;
      var restoredProgress = false;
      var checkpointCount = store.playbackProgresses.length;
      var completedCount = store.completedStories.length;
      var restoredCollections = false;
      var collectionTotalCount = collectionsStore?.snapshot.totalCount ?? 0;
      var restoredSettings = false;
      var restoredAiSettings = false;
      var restoredAiProviderCount = 0;
      var restoredAiKeyCount = 0;
      try {
        if (plannedProgress != null) {
          await store.replacePlaybackData(
            progresses: plannedProgress.progresses,
            completed: plannedProgress.completed,
          );
          appliedAny = true;
          restoredProgress = true;
          checkpointCount = plannedProgress.progresses.length;
          completedCount = plannedProgress.completed.length;
        }
        if (plannedCollections != null && collectionsStore != null) {
          await collectionsStore!.replaceAll(plannedCollections);
          appliedAny = true;
          restoredCollections = true;
          collectionTotalCount = plannedCollections.totalCount;
        }
        if (plannedSettings != null) {
          await store.setPlaybackSettings(plannedSettings);
          appliedAny = true;
          restoredSettings = true;
        }
        if (plannedAiSettings != null && aiSettingsRepository != null) {
          await aiSettingsRepository!.importSnapshot(
            settings: plannedAiSettings.settings,
            providerApiKeys: plannedAiSettings.providerApiKeys,
            imageApiKey: plannedAiSettings.imageApiKey,
            overwrite: mode == BackupRestoreMode.overwrite,
          );
          appliedAny = true;
          restoredAiSettings = true;
          restoredAiProviderCount =
              plannedAiSettings.settings.chat.effectiveProviders.length;
          restoredAiKeyCount =
              plannedAiSettings.providerApiKeys.values
                  .where((key) => key.isNotEmpty)
                  .length +
              (plannedAiSettings.imageApiKey.isNotEmpty ? 1 : 0);
        }
        for (final write in plannedWrites) {
          await editorStorage.writeRawDraft(
            id: write.id,
            metadataBytes: write.metadataBytes,
            positionBytes: write.positionBytes,
            assets: write.assets,
          );
          appliedAny = true;
        }
        for (final id in plannedDeletes) {
          await editorStorage.delete(id);
          appliedAny = true;
        }
      } catch (error) {
        if (appliedAny) {
          throw BackupException('写入本地数据时中断，恢复可能仅部分生效，请重试恢复：$error');
        }
        rethrow;
      }

      final completedAt = _clock().toUtc();
      final result = RestoreResult(
        completedAt: completedAt,
        restoredProgress: restoredProgress,
        checkpointCount: checkpointCount,
        completedCount: completedCount,
        restoredCollections: restoredCollections,
        collectionTotalCount: collectionTotalCount,
        restoredSettings: restoredSettings,
        restoredAiSettings: restoredAiSettings,
        aiProviderCount: restoredAiProviderCount,
        aiKeyCount: restoredAiKeyCount,
        addedProjects: addedProjects,
        updatedProjects: updatedProjects,
        skippedProjects: skippedProjects,
        conflictCopies: conflictCopies,
        deletedProjects: deletedProjects,
      );
      await _safeSaveLastRecord(
        BackupLastRecord(
          action: 'restore',
          provider: config.activeProvider,
          at: completedAt,
          success: true,
          summary: result.toSummaryText(),
        ),
      );
      return result;
    } catch (error) {
      if (error is! BackupException || !error.isCancelled) {
        await _safeSaveLastRecord(
          BackupLastRecord(
            action: 'restore',
            provider: config.activeProvider,
            at: _clock().toUtc(),
            success: false,
            summary: '$error',
          ),
        );
      }
      rethrow;
    } finally {
      remote.close();
    }
  }

  /// 将结构化 JSON 对象写入内容寻址路径；远端已存在时直接复用。
  Future<int> _putContentAddressedObject(
    BackupRemoteClient remote,
    String sha256Hex,
    Uint8List bytes, {
    required String contentType,
    BackupCancelToken? cancelToken,
  }) async {
    final path = BackupRemotePaths.object(sha256Hex);
    final exists = await remote.head(path, cancelToken: cancelToken);
    if (exists) return 0;
    await remote.put(
      path,
      bytes,
      contentType: contentType,
      cancelToken: cancelToken,
    );
    return bytes.length;
  }

  /// 持久化最近一次备份/恢复摘要时隔离异常，避免掩盖主流程结果或原始错误。
  Future<void> _safeSaveLastRecord(BackupLastRecord record) async {
    try {
      await configRepository.saveLastRecord(record);
    } catch (_) {
      // 状态摘要写入失败不影响已完成的备份/恢复结果。
    }
  }

  /// 清理新清单不再引用的远端对象；列举失败时用旧清单差集兜底，删除失败不抛出。
  Future<void> _cleanupStaleRemoteObjects(
    BackupRemoteClient remote, {
    required BackupManifest manifest,
    required BackupManifest? previous,
    BackupCancelToken? cancelToken,
  }) async {
    final referenced = _manifestReferencedPaths(manifest);
    final stale = <String>{};
    for (final dir in const ['objects', 'blobs']) {
      if (cancelToken?.isCancelled == true) return;
      try {
        final listed = await remote.list(dir, cancelToken: cancelToken);
        for (final path in listed) {
          if (BackupRemotePaths.isValidContentAddressedPath(path, dir: dir) &&
              !referenced.contains(path)) {
            stale.add(path);
          }
        }
      } catch (_) {
        // 服务端不支持列举目录时，后续旧清单差集仍可清理刚被替换的对象。
      }
    }
    if (previous != null) {
      for (final path in _manifestReferencedPaths(previous)) {
        if (BackupRemotePaths.isValidContentAddressedPath(path) &&
            !referenced.contains(path)) {
          stale.add(path);
        }
      }
    }
    if (stale.isEmpty) return;
    await _runBounded(stale.toList(), _maxBlobConcurrency, (path) async {
      if (cancelToken?.isCancelled == true) return;
      try {
        await remote.delete(path, cancelToken: cancelToken);
      } catch (_) {
        // 单条旧对象删除失败不阻断其余清理，也不能让已提交的清单回退为失败。
      }
    });
  }

  static Set<String> _manifestReferencedPaths(BackupManifest manifest) {
    return <String>{
      if (manifest.progress != null)
        BackupRemotePaths.object(manifest.progress!.sha256),
      if (manifest.collections != null)
        BackupRemotePaths.object(manifest.collections!.sha256),
      if (manifest.settings != null)
        BackupRemotePaths.object(manifest.settings!.sha256),
      if (manifest.aiSettings != null)
        BackupRemotePaths.object(manifest.aiSettings!.sha256),
      for (final project in manifest.projects) ...[
        BackupRemotePaths.object(project.metaSha256),
        if (project.positionSha256 != null)
          BackupRemotePaths.object(project.positionSha256!),
      ],
      for (final sha in manifest.blobs.keys) BackupRemotePaths.blob(sha),
    };
  }
}

/// 限制并发数执行异步队列，首个异常会尽快冒泡。
Future<void> _runBounded<T>(
  List<T> items,
  int maxConcurrency,
  Future<void> Function(T item) action,
) async {
  var nextIndex = 0;
  Object? firstError;
  StackTrace? firstStack;

  Future<void> worker() async {
    while (firstError == null) {
      final index = nextIndex++;
      if (index >= items.length) return;
      try {
        await action(items[index]);
      } catch (error, stack) {
        firstError ??= error;
        firstStack ??= stack;
        return;
      }
    }
  }

  final count = items.length < maxConcurrency ? items.length : maxConcurrency;
  await Future.wait([for (var i = 0; i < count; i++) worker()]);
  if (firstError != null) {
    Error.throwWithStackTrace(firstError!, firstStack!);
  }
}

class _PlannedDraftWrite {
  const _PlannedDraftWrite({
    required this.id,
    required this.metadataBytes,
    this.positionBytes,
    this.assets = const {},
  });

  final String id;
  final Uint8List metadataBytes;
  final Uint8List? positionBytes;
  final Map<String, Uint8List> assets;
}

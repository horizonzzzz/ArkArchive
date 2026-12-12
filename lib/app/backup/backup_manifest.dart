import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_player/data/playback_progress.dart';

/// 备份清单格式版本；高于此版本时拒绝盲目解析，提示升级客户端。
const int backupSchemaVersion = 1;

final _validSha256Pattern = RegExp(r'^[a-f0-9]{64}$');
final _validAssetKeyPattern = RegExp(r'^(local|prts)_[a-f0-9]{64}$');

/// 校验 64 位小写十六进制 SHA-256 摘要，防止畸形清单引发越界或路径穿越。
bool isValidBackupSha256(String value) => _validSha256Pattern.hasMatch(value);

/// 远端对象逻辑路径约定（WebDAV 与 S3 共用）。
abstract final class BackupRemotePaths {
  static const manifest = 'manifest.json';

  // 旧版固定路径（用于读取早期未开启内容寻址的备份清单）。
  static const legacyReadingProgress = 'progress/reading-progress.json';
  static const legacyPlaybackSettings = 'settings/playback-settings.json';
  static String legacyProjectMeta(String id) => 'projects/$id/meta.json';
  static String legacyProjectPosition(String id) =>
      'projects/$id/position.json';

  // 兼容旧测试与既有引用的别名。
  static const readingProgress = legacyReadingProgress;
  static const playbackSettings = legacyPlaybackSettings;
  static String projectMeta(String id) => legacyProjectMeta(id);
  static String projectPosition(String id) => legacyProjectPosition(id);

  /// 内容寻址结构化对象路径（阅读进度、偏好、作品元数据与游标），
  /// 写入时不覆盖旧快照引用的对象，确保中途取消/失败后远端仍保持一致。
  static String object(String sha256Hex) {
    if (!isValidBackupSha256(sha256Hex)) {
      throw FormatException('远端对象摘要格式无效：$sha256Hex');
    }
    return 'objects/${sha256Hex.substring(0, 2)}/$sha256Hex';
  }

  /// 内容寻址素材数据块路径。
  static String blob(String sha256Hex) {
    if (!isValidBackupSha256(sha256Hex)) {
      throw FormatException('远端素材摘要格式无效：$sha256Hex');
    }
    return 'blobs/${sha256Hex.substring(0, 2)}/$sha256Hex';
  }
}

/// 恢复策略。
enum BackupRestoreMode {
  /// 智能合并：保留双方不冲突数据，阅读进度取较新，创作冲突将旧版另存为副本。
  merge,

  /// 以远端快照覆盖所选范围内的本地数据。
  overwrite,
}

/// 远端阅读进度摘要。
class BackupProgressSummary {
  const BackupProgressSummary({
    required this.sha256,
    required this.checkpointCount,
    required this.completedCount,
  });

  final String sha256;
  final int checkpointCount;
  final int completedCount;

  Map<String, Object> toJson() => {
    'sha256': sha256,
    'checkpointCount': checkpointCount,
    'completedCount': completedCount,
  };

  static BackupProgressSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final hash = raw['sha256'];
    final checkpoints = raw['checkpointCount'];
    final completed = raw['completedCount'];
    if (hash is! String ||
        !isValidBackupSha256(hash) ||
        checkpoints is! int ||
        checkpoints < 0 ||
        completed is! int ||
        completed < 0) {
      throw const FormatException('远端阅读进度摘要格式无效');
    }
    return BackupProgressSummary(
      sha256: hash,
      checkpointCount: checkpoints,
      completedCount: completed,
    );
  }
}

/// 远端应用偏好摘要。
class BackupSettingsSummary {
  const BackupSettingsSummary({required this.sha256});

  final String sha256;

  Map<String, Object> toJson() => {'sha256': sha256};

  static BackupSettingsSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final hash = raw['sha256'];
    if (hash is! String || !isValidBackupSha256(hash)) {
      throw const FormatException('远端应用偏好摘要格式无效');
    }
    return BackupSettingsSummary(sha256: hash);
  }
}

/// 远端个人收藏与台词摘录摘要。
class BackupCollectionsSummary {
  const BackupCollectionsSummary({
    required this.sha256,
    required this.chapterCount,
    required this.characterCount,
    required this.quoteCount,
  });

  final String sha256;
  final int chapterCount;
  final int characterCount;
  final int quoteCount;

  int get totalCount => chapterCount + characterCount + quoteCount;

  Map<String, Object> toJson() => {
    'sha256': sha256,
    'chapterCount': chapterCount,
    'characterCount': characterCount,
    'quoteCount': quoteCount,
  };

  static BackupCollectionsSummary? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final hash = raw['sha256'];
    final chapters = raw['chapterCount'];
    final characters = raw['characterCount'];
    final quotes = raw['quoteCount'];
    if (hash is! String ||
        !isValidBackupSha256(hash) ||
        chapters is! int ||
        chapters < 0 ||
        characters is! int ||
        characters < 0 ||
        quotes is! int ||
        quotes < 0) {
      throw const FormatException('远端个人收藏摘要格式无效');
    }
    return BackupCollectionsSummary(
      sha256: hash,
      chapterCount: chapters,
      characterCount: characters,
      quoteCount: quotes,
    );
  }
}

/// 远端单个创作作品索引。
class BackupProjectEntry {
  const BackupProjectEntry({
    required this.id,
    required this.title,
    required this.updatedAt,
    required this.metaSha256,
    this.positionSha256,
    this.assets = const {},
    this.totalBytes = 0,
  });

  final String id;
  final String title;
  final DateTime updatedAt;
  final String metaSha256;
  final String? positionSha256;

  /// 本地素材键（`local_<sha256>` / `prts_<hash>`）到远端 blob SHA-256 的映射。
  final Map<String, String> assets;
  final int totalBytes;

  Map<String, Object> toJson() => {
    'id': id,
    'title': title,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'metaSha256': metaSha256,
    'positionSha256': ?positionSha256,
    'assets': assets,
    'totalBytes': totalBytes,
  };

  factory BackupProjectEntry.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final title = json['title'];
    final updatedAtRaw = json['updatedAt'];
    final metaSha256 = json['metaSha256'];
    if (id is! String ||
        !RegExp(r'^[a-f0-9]{32}$').hasMatch(id) ||
        title is! String ||
        updatedAtRaw is! String ||
        metaSha256 is! String ||
        !isValidBackupSha256(metaSha256)) {
      throw const FormatException('远端作品索引格式无效');
    }
    final rawPositionSha = json['positionSha256'];
    String? positionSha256;
    if (rawPositionSha != null) {
      if (rawPositionSha is! String || !isValidBackupSha256(rawPositionSha)) {
        throw const FormatException('远端作品游标摘要格式无效');
      }
      positionSha256 = rawPositionSha;
    }
    final updatedAt = DateTime.tryParse(updatedAtRaw)?.toUtc();
    if (updatedAt == null) throw const FormatException('远端作品更新时间无效');
    final rawAssets = json['assets'];
    final assets = <String, String>{};
    if (rawAssets is Map) {
      for (final entry in rawAssets.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String ||
            !_validAssetKeyPattern.hasMatch(key) ||
            value is! String ||
            !isValidBackupSha256(value)) {
          throw const FormatException('远端作品素材索引格式无效');
        }
        assets[key] = value;
      }
    }
    final rawTotalBytes = json['totalBytes'];
    final totalBytes = rawTotalBytes is int && rawTotalBytes >= 0
        ? rawTotalBytes
        : 0;
    return BackupProjectEntry(
      id: id,
      title: title,
      updatedAt: updatedAt,
      metaSha256: metaSha256,
      positionSha256: positionSha256,
      assets: Map.unmodifiable(assets),
      totalBytes: totalBytes,
    );
  }
}

/// 远端顶层备份清单（`manifest.json`）。
class BackupManifest {
  const BackupManifest({
    this.schemaVersion = backupSchemaVersion,
    required this.appVersion,
    required this.updatedAt,
    required this.deviceName,
    this.contentAddressedObjects = true,
    this.progress,
    this.collections,
    this.settings,
    this.projects = const [],
    this.blobs = const {},
  });

  final int schemaVersion;
  final String appVersion;
  final DateTime updatedAt;
  final String deviceName;

  /// 结构化对象（阅读进度、收藏与摘录、偏好、作品元数据与游标）是否存储在内容寻址 `objects/` 路径。
  /// 旧版备份清单缺少该字段时按 `false` 处理，回退读取旧固定路径以保持向后兼容。
  final bool contentAddressedObjects;
  final BackupProgressSummary? progress;
  final BackupCollectionsSummary? collections;
  final BackupSettingsSummary? settings;
  final List<BackupProjectEntry> projects;

  /// 已存在于远端的 blob SHA-256 到字节大小的索引。
  final Map<String, int> blobs;

  int get totalProjectBytes =>
      projects.fold(0, (sum, entry) => sum + entry.totalBytes);

  String readingProgressPath() => contentAddressedObjects && progress != null
      ? BackupRemotePaths.object(progress!.sha256)
      : BackupRemotePaths.legacyReadingProgress;

  String collectionsPath() => BackupRemotePaths.object(collections!.sha256);

  String playbackSettingsPath() => contentAddressedObjects && settings != null
      ? BackupRemotePaths.object(settings!.sha256)
      : BackupRemotePaths.legacyPlaybackSettings;

  String projectMetaPath(BackupProjectEntry entry) => contentAddressedObjects
      ? BackupRemotePaths.object(entry.metaSha256)
      : BackupRemotePaths.legacyProjectMeta(entry.id);

  String projectPositionPath(BackupProjectEntry entry) =>
      contentAddressedObjects && entry.positionSha256 != null
      ? BackupRemotePaths.object(entry.positionSha256!)
      : BackupRemotePaths.legacyProjectPosition(entry.id);

  Map<String, Object> toJson() => {
    'schemaVersion': schemaVersion,
    'appVersion': appVersion,
    'updatedAt': updatedAt.toUtc().toIso8601String(),
    'deviceName': deviceName,
    'contentAddressedObjects': contentAddressedObjects,
    if (progress != null) 'progress': progress!.toJson(),
    if (collections != null) 'collections': collections!.toJson(),
    if (settings != null) 'settings': settings!.toJson(),
    'projects': [for (final project in projects) project.toJson()],
    'blobs': blobs,
  };

  Uint8List encodeBytes() =>
      Uint8List.fromList(utf8.encode(jsonEncode(toJson())));

  factory BackupManifest.decodeBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('远端备份清单格式无效');
    }
    final version = decoded['schemaVersion'];
    if (version is! int || version < 1) {
      throw const FormatException('远端备份清单缺少有效版本号');
    }
    if (version > backupSchemaVersion) {
      throw FormatException(
        '远端备份版本（v$version）高于当前客户端支持版本（v$backupSchemaVersion），请先更新应用',
      );
    }
    final updatedAtRaw = decoded['updatedAt'];
    final updatedAt = updatedAtRaw is String
        ? DateTime.tryParse(updatedAtRaw)?.toUtc()
        : null;
    if (updatedAt == null) throw const FormatException('远端备份清单更新时间无效');
    final rawProjects = decoded['projects'];
    final projects = <BackupProjectEntry>[];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        if (item is Map<String, dynamic>) {
          projects.add(BackupProjectEntry.fromJson(item));
        }
      }
    }
    final rawBlobs = decoded['blobs'];
    final blobs = <String, int>{};
    if (rawBlobs is Map) {
      for (final entry in rawBlobs.entries) {
        final key = entry.key;
        final value = entry.value;
        if (key is! String ||
            !isValidBackupSha256(key) ||
            value is! int ||
            value < 0) {
          throw const FormatException('远端素材索引格式无效');
        }
        blobs[key] = value;
      }
    }
    return BackupManifest(
      schemaVersion: version,
      appVersion:
          decoded['appVersion'] is String ? decoded['appVersion'] as String : '',
      updatedAt: updatedAt,
      deviceName:
          decoded['deviceName'] is String ? decoded['deviceName'] as String : '',
      contentAddressedObjects: decoded['contentAddressedObjects'] == true,
      progress: BackupProgressSummary.fromJson(decoded['progress']),
      collections: BackupCollectionsSummary.fromJson(decoded['collections']),
      settings: BackupSettingsSummary.fromJson(decoded['settings']),
      projects: List.unmodifiable(projects),
      blobs: Map.unmodifiable(blobs),
    );
  }
}

/// 远端阅读进度快照（`progress/reading-progress.json`）。
class ReadingProgressSnapshot {
  const ReadingProgressSnapshot({
    required this.progresses,
    required this.completed,
  });

  final Map<String, PlaybackProgress> progresses;
  final Set<String> completed;

  Uint8List encodeBytes() {
    final sortedKeys = progresses.keys.toList()..sort();
    final sortedCompleted = completed.toList()..sort();
    final payload = {
      'version': 1,
      'progresses': [
        for (final key in sortedKeys) progresses[key]!.toJson(),
      ],
      'completed': sortedCompleted,
    };
    return Uint8List.fromList(utf8.encode(jsonEncode(payload)));
  }

  factory ReadingProgressSnapshot.decodeBytes(Uint8List bytes) {
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('远端阅读进度格式无效');
    }
    final progresses = <String, PlaybackProgress>{};
    final rawProgresses = decoded['progresses'];
    if (rawProgresses is List) {
      for (final item in rawProgresses) {
        if (item is Map<String, dynamic>) {
          final progress = PlaybackProgress.fromJson(item);
          progresses[progress.path] = progress;
        }
      }
    }
    final completed = <String>{};
    final rawCompleted = decoded['completed'];
    if (rawCompleted is List) {
      completed.addAll(
        rawCompleted.whereType<String>().where((path) => path.isNotEmpty),
      );
    }
    return ReadingProgressSnapshot(
      progresses: Map.unmodifiable(progresses),
      completed: Set.unmodifiable(completed),
    );
  }
}

/// 合并本地与远端阅读进度。
ReadingProgressSnapshot mergeReadingProgress({
  required ReadingProgressSnapshot local,
  required ReadingProgressSnapshot remote,
  required BackupRestoreMode mode,
}) {
  if (mode == BackupRestoreMode.overwrite) {
    return remote;
  }
  final mergedCompleted = <String>{...local.completed, ...remote.completed};
  final mergedProgresses = <String, PlaybackProgress>{...local.progresses};
  for (final entry in remote.progresses.entries) {
    final existing = mergedProgresses[entry.key];
    if (existing == null) {
      mergedProgresses[entry.key] = entry.value;
      continue;
    }
    if (_shouldPreferRemoteProgress(existing, entry.value)) {
      mergedProgresses[entry.key] = entry.value;
    }
  }
  return ReadingProgressSnapshot(
    progresses: Map.unmodifiable(mergedProgresses),
    completed: Set.unmodifiable(mergedCompleted),
  );
}

bool _shouldPreferRemoteProgress(
  PlaybackProgress local,
  PlaybackProgress remote,
) {
  final localTime = local.updatedAt;
  final remoteTime = remote.updatedAt;
  if (localTime != null && remoteTime != null) {
    if (remoteTime.isAfter(localTime)) return true;
    if (localTime.isAfter(remoteTime)) return false;
  } else if (remoteTime != null && localTime == null) {
    return true;
  } else if (localTime != null && remoteTime == null) {
    return false;
  }
  // 两者都缺少时间戳或时间戳相同时，保留进度更靠前的断点。
  return remote.checkpoint.cursor > local.checkpoint.cursor;
}

/// 单个远端作品恢复动作。
enum ProjectRestoreAction {
  /// 本地不存在，直接下载并写入。
  downloadNew,

  /// 内容摘要一致，跳过。
  skipIdentical,

  /// 直接使用远端覆盖本地同 ID 作品（覆盖模式）。
  overwriteLocal,

  /// 冲突且远端更新：将本地旧版另存为新副本，再写入远端为原 ID。
  remoteNewerSaveLocalCopy,

  /// 冲突且本地更新（或同时）：保留本地为原 ID，将远端另存为新副本。
  localNewerSaveRemoteCopy,
}

/// 规划单个远端作品的恢复动作。
ProjectRestoreAction planProjectRestoreAction({
  required BackupProjectEntry remote,
  required EditorRawDraft? local,
  required BackupRestoreMode mode,
}) {
  if (local == null) return ProjectRestoreAction.downloadNew;
  final localMetaSha = sha256.convert(local.metadataBytes).toString();
  final localPosBytes = local.positionBytes;
  final localPosSha = localPosBytes != null && localPosBytes.isNotEmpty
      ? sha256.convert(localPosBytes).toString()
      : null;
  if (localMetaSha == remote.metaSha256 &&
      localPosSha == remote.positionSha256 &&
      _mapsEqual(local.assetDigests, remote.assets)) {
    return ProjectRestoreAction.skipIdentical;
  }
  if (mode == BackupRestoreMode.overwrite) {
    return ProjectRestoreAction.overwriteLocal;
  }
  if (remote.updatedAt.isAfter(local.updatedAt)) {
    return ProjectRestoreAction.remoteNewerSaveLocalCopy;
  }
  return ProjectRestoreAction.localNewerSaveRemoteCopy;
}

/// 生成冲突副本标题（附加精确到分钟的本地时间标签），并保证总长度不超过编辑器 120 字符上限。
String buildConflictCopyTitle(String originalTitle, DateTime sourceUpdatedAt) {
  final local = sourceUpdatedAt.toLocal();
  final y = local.year.toString().padLeft(4, '0');
  final m = local.month.toString().padLeft(2, '0');
  final d = local.day.toString().padLeft(2, '0');
  final hh = local.hour.toString().padLeft(2, '0');
  final mm = local.minute.toString().padLeft(2, '0');
  final suffix = '（冲突副本 $y-$m-$d $hh:$mm）';
  final rawBase = originalTitle.trim().isEmpty ? '未命名作品' : originalTitle.trim();
  final maxBaseUnits = 120 - suffix.length;
  final base = _truncateUtf16Safe(rawBase, maxBaseUnits);
  return '$base$suffix';
}

/// 按 Unicode 码点边界截断，保证 UTF-16 `length <= maxCodeUnits` 且不切坏代理对。
String _truncateUtf16Safe(String input, int maxCodeUnits) {
  if (maxCodeUnits <= 0) return '';
  if (input.length <= maxCodeUnits) return input;
  final buffer = StringBuffer();
  var used = 0;
  for (final rune in input.runes) {
    final unitCount = rune > 0xFFFF ? 2 : 1;
    if (used + unitCount > maxCodeUnits) break;
    buffer.writeCharCode(rune);
    used += unitCount;
  }
  final truncated = buffer.toString().trimRight();
  return truncated.isEmpty ? '未命名作品' : truncated;
}

bool _mapsEqual(Map<String, String> a, Map<String, String> b) {
  if (a.length != b.length) return false;
  for (final entry in a.entries) {
    if (b[entry.key] != entry.value) return false;
  }
  return true;
}

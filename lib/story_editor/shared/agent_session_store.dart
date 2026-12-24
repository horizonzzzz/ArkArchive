import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';

/// 原句索引表的条目：编辑后仍能按稳定引用找回用户原句。
class OriginalSentenceEntry {
  const OriginalSentenceEntry({
    required this.id,
    required this.text,
    this.sceneRef,
    this.beatRef,
    this.commandRef,
    this.sourceRevision = 0,
    this.originalText,
    this.note = '',
    this.createdAt,
  });

  final String id, text;
  final String? sceneRef, beatRef, commandRef;
  final int sourceRevision;

  /// 改写前文本；null 表示尚未改写。
  final String? originalText;
  final String note;
  final DateTime? createdAt;


  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'sceneRef': sceneRef,
    'beatRef': beatRef,
    'commandRef': commandRef,
    'sourceRevision': sourceRevision,
    'originalText': originalText,
    'note': note,
    'createdAt': createdAt?.toIso8601String(),
  };

  static OriginalSentenceEntry? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], text = raw['text'];
    if (id is! String || text is! String) return null;
    return OriginalSentenceEntry(
      id: id,
      text: text,
      sceneRef: raw['sceneRef'] is String ? raw['sceneRef'] as String : null,
      beatRef: raw['beatRef'] is String ? raw['beatRef'] as String : null,
      commandRef:
          raw['commandRef'] is String ? raw['commandRef'] as String : null,
      sourceRevision: raw['sourceRevision'] is int
          ? raw['sourceRevision'] as int
          : 0,
      originalText:
          raw['originalText'] is String ? raw['originalText'] as String : null,
      note: raw['note'] is String ? raw['note'] as String : '',
      createdAt: DateTime.tryParse(raw['createdAt']?.toString() ?? ''),
    );
  }
}

/// 已确认约束的类型。推断类约束只能作为建议，不能当作用户硬要求执行。
enum ConstraintKind { hardRequirement, preference, inference }

const _constraintNames = {
  ConstraintKind.hardRequirement: 'hardRequirement',
  ConstraintKind.preference: 'preference',
  ConstraintKind.inference: 'inference',
};

ConstraintKind _constraintKindOf(Object? raw) => switch (raw) {
  'hardRequirement' => ConstraintKind.hardRequirement,
  'preference' => ConstraintKind.preference,
  _ => ConstraintKind.inference,
};

/// 用户已确认的约束。
class ConfirmedConstraint {
  const ConfirmedConstraint({
    required this.id,
    required this.text,
    required this.kind,
    this.source = '',
    this.createdAt,
    this.active = true,
  });

  final String id, text;
  final ConstraintKind kind;
  final String source;
  final DateTime? createdAt;
  final bool active;

  Map<String, Object?> toJson() => {
    'id': id,
    'text': text,
    'kind': _constraintNames[kind],
    'source': source,
    'createdAt': createdAt?.toIso8601String(),
    'active': active,
  };

  static ConfirmedConstraint? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], text = raw['text'];
    if (id is! String || text is! String) return null;
    return ConfirmedConstraint(
      id: id,
      text: text,
      kind: _constraintKindOf(raw['kind']),
      source: raw['source'] is String ? raw['source'] as String : '',
      createdAt: DateTime.tryParse(raw['createdAt']?.toString() ?? ''),
      active: raw['active'] != false,
    );
  }
}

/// `requestId` 防重记录：保存请求哈希与结果摘要，重试时原样返回。
class RequestRecord {
  const RequestRecord({
    required this.requestId,
    required this.requestHash,
    required this.resultSummary,
    this.revision,
    this.createdAt,
    this.result,
  });

  final String requestId, requestHash, resultSummary;
  final int? revision;
  final DateTime? createdAt;

  /// 完整结果（JSON 可序列化）；用于重放时恢复引用与差异。
  final Object? result;

  Map<String, Object?> toJson() => {
    'requestId': requestId,
    'requestHash': requestHash,
    'resultSummary': resultSummary,
    'revision': revision,
    'createdAt': createdAt?.toIso8601String(),
    if (result != null) 'result': result,
  };

  static RequestRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['requestId'], hash = raw['requestHash'];
    if (id is! String || hash is! String) return null;
    return RequestRecord(
      requestId: id,
      requestHash: hash,
      resultSummary: raw['resultSummary'] is String
          ? raw['resultSummary'] as String
          : '',
      revision: raw['revision'] is int ? raw['revision'] as int : null,
      createdAt: DateTime.tryParse(raw['createdAt']?.toString() ?? ''),
      result: raw['result'],
    );
  }
}

/// 「结果未知，可能已计费」记录：外部调用超时或中断时登记，避免静默重试重复计费。
class UnknownBillingRecord {
  const UnknownBillingRecord({
    required this.requestId,
    required this.tool,
    this.startedAt,
    this.note = '',
    this.resolved = false,
  });

  final String requestId, tool;
  final DateTime? startedAt;
  final String note;
  final bool resolved;

  Map<String, Object?> toJson() => {
    'requestId': requestId,
    'tool': tool,
    'startedAt': startedAt?.toIso8601String(),
    'note': note,
    'resolved': resolved,
  };

  static UnknownBillingRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['requestId'], tool = raw['tool'];
    if (id is! String || tool is! String) return null;
    return UnknownBillingRecord(
      requestId: id,
      tool: tool,
      startedAt: DateTime.tryParse(raw['startedAt']?.toString() ?? ''),
      note: raw['note'] is String ? raw['note'] as String : '',
      resolved: raw['resolved'] == true,
    );
  }
}

/// 待采用候选（生成的图片、改写后的台词等），由用户确认后才会写入作品。
class PendingCandidate {
  const PendingCandidate({
    required this.id,
    required this.kind,
    this.assetKey,
    this.summary = '',
    this.payload = const {},
    this.createdAt,
  });

  final String id, kind, summary;
  final String? assetKey;
  final Map<String, Object?> payload;
  final DateTime? createdAt;

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind,
    'assetKey': assetKey,
    'summary': summary,
    'payload': payload,
    'createdAt': createdAt?.toIso8601String(),
  };

  static PendingCandidate? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], kind = raw['kind'];
    if (id is! String || kind is! String) return null;
    return PendingCandidate(
      id: id,
      kind: kind,
      assetKey: raw['assetKey'] is String ? raw['assetKey'] as String : null,
      summary: raw['summary'] is String ? raw['summary'] as String : '',
      payload: raw['payload'] is Map
          ? Map<String, Object?>.from(raw['payload'] as Map)
          : const {},
      createdAt: DateTime.tryParse(raw['createdAt']?.toString() ?? ''),
    );
  }
}

/// 工作副本元数据：来源作品、归属、版本、脏标记与暂存素材键。
class WorkingCopyMeta {
  const WorkingCopyMeta({
    required this.copyId,
    required this.sourceProjectId,
    required this.title,
    this.revision = 0,
    this.createdAt,
    this.updatedAt,
    this.baseFingerprint = '',
    this.baseUpdatedAt,
    this.dirty = false,
    this.ownerKind = '',
    this.ownerSessionId = '',
    this.stagedAssetKeys = const [],
    this.pendingAttachmentKeys = const [],
  });

  final String copyId, sourceProjectId, title;
  final int revision;
  final DateTime? createdAt, updatedAt, baseUpdatedAt;

  /// 打开/复制时原作品的内容指纹，合并回原作品前用于发现外部修改。
  final String baseFingerprint;
  final bool dirty;
  final String ownerKind, ownerSessionId;
  final List<String> stagedAssetKeys, pendingAttachmentKeys;

  WorkingCopyMeta copyWith({
    String? title,
    int? revision,
    DateTime? updatedAt,
    bool? dirty,
    String? ownerKind,
    String? ownerSessionId,
    List<String>? stagedAssetKeys,
    List<String>? pendingAttachmentKeys,
  }) => WorkingCopyMeta(
    copyId: copyId,
    sourceProjectId: sourceProjectId,
    title: title ?? this.title,
    revision: revision ?? this.revision,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    baseFingerprint: baseFingerprint,
    baseUpdatedAt: baseUpdatedAt,
    dirty: dirty ?? this.dirty,
    ownerKind: ownerKind ?? this.ownerKind,
    ownerSessionId: ownerSessionId ?? this.ownerSessionId,
    stagedAssetKeys: stagedAssetKeys ?? this.stagedAssetKeys,
    pendingAttachmentKeys: pendingAttachmentKeys ?? this.pendingAttachmentKeys,
  );

  Map<String, Object?> toJson() => {
    'copyId': copyId,
    'sourceProjectId': sourceProjectId,
    'title': title,
    'revision': revision,
    'createdAt': createdAt?.toIso8601String(),
    'updatedAt': updatedAt?.toIso8601String(),
    'baseFingerprint': baseFingerprint,
    'baseUpdatedAt': baseUpdatedAt?.toIso8601String(),
    'dirty': dirty,
    'ownerKind': ownerKind,
    'ownerSessionId': ownerSessionId,
    'stagedAssetKeys': stagedAssetKeys,
    'pendingAttachmentKeys': pendingAttachmentKeys,
  };

  static WorkingCopyMeta? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final copyId = raw['copyId'], source = raw['sourceProjectId'];
    if (copyId is! String || source is! String) return null;
    return WorkingCopyMeta(
      copyId: copyId,
      sourceProjectId: source,
      title: raw['title'] is String ? raw['title'] as String : '',
      revision: raw['revision'] is int ? raw['revision'] as int : 0,
      createdAt: DateTime.tryParse(raw['createdAt']?.toString() ?? ''),
      updatedAt: DateTime.tryParse(raw['updatedAt']?.toString() ?? ''),
      baseFingerprint: raw['baseFingerprint'] is String
          ? raw['baseFingerprint'] as String
          : '',
      baseUpdatedAt: DateTime.tryParse(raw['baseUpdatedAt']?.toString() ?? ''),
      dirty: raw['dirty'] == true,
      ownerKind: raw['ownerKind'] is String ? raw['ownerKind'] as String : '',
      ownerSessionId: raw['ownerSessionId'] is String
          ? raw['ownerSessionId'] as String
          : '',
      stagedAssetKeys: _stringList(raw['stagedAssetKeys']),
      pendingAttachmentKeys: _stringList(raw['pendingAttachmentKeys']),
    );
  }
}

/// 单个作品隔离的会话持久化数据。
class AgentProjectSessionData {
  AgentProjectSessionData({
    required this.projectId,
    this.schemaVersion = 1,
    List<Map<String, Object?>>? messages,
    List<OriginalSentenceEntry>? originalSentences,
    List<ConfirmedConstraint>? constraints,
    Map<String, RequestRecord>? requestRecords,
    List<UnknownBillingRecord>? unknownBilling,
    List<PendingCandidate>? pendingCandidates,
    this.contextSummary,
    int compressedMessageCount = 0,
    this.workingCopy,
    this.refTable,
    this.activeContext,
    this.workingProjectJson,
  }) : messages = messages ?? [],
       originalSentences = originalSentences ?? [],
       constraints = constraints ?? [],
       requestRecords = requestRecords ?? {},
       unknownBilling = unknownBilling ?? [],
       pendingCandidates = pendingCandidates ?? [],
       compressedMessageCount = compressedMessageCount < 0
           ? 0
           : compressedMessageCount;

  final String projectId;
  final int schemaVersion;

  /// 对话消息列表（结构化 JSON，字段由上层 Agent 约定）。
  final List<Map<String, Object?>> messages;
  final List<OriginalSentenceEntry> originalSentences;
  final List<ConfirmedConstraint> constraints;
  final Map<String, RequestRecord> requestRecords;
  final List<UnknownBillingRecord> unknownBilling;
  final List<PendingCandidate> pendingCandidates;

  /// 仅发送给模型的早期历史压缩摘要；`messages` 仍保留完整原文。
  final String? contextSummary;

  /// `messages` 开头已被 [contextSummary] 覆盖的消息条数。
  final int compressedMessageCount;

  /// 工作副本元数据；没有未交付副本时为 null。
  final WorkingCopyMeta? workingCopy;

  /// 引用表的 JSON 快照，与工作副本版本对齐。
  final Map<String, Object?>? refTable;
  final Map<String, Object?>? activeContext;

  /// 工作副本本身的 JSON；仅用于恢复未交付编辑，不进入作品列表。
  final Map<String, Object?>? workingProjectJson;

  Map<String, Object?> toJson() => {
    'version': schemaVersion,
    'projectId': projectId,
    'messages': messages,
    'contextSummary': contextSummary,
    'compressedMessageCount': compressedMessageCount,
    'originalSentences': [for (final item in originalSentences) item.toJson()],
    'constraints': [for (final item in constraints) item.toJson()],
    'requestRecords': {
      for (final entry in requestRecords.entries)
        entry.key: entry.value.toJson(),
    },
    'unknownBilling': [for (final item in unknownBilling) item.toJson()],
    'pendingCandidates': [for (final item in pendingCandidates) item.toJson()],
    'workingCopy': workingCopy?.toJson(),
    'refTable': refTable,
    'activeContext': activeContext,
    'workingProjectJson': workingProjectJson,
  };

  String encode() => jsonEncode(toJson());

  /// 反序列化；结构损坏时返回空数据而不是崩溃，避免一条坏记录让作品永久打不开。
  static AgentProjectSessionData decode(
    String source, {
    required String projectId,
  }) {
    try {
      final raw = jsonDecode(source);
      if (raw is! Map) return AgentProjectSessionData(projectId: projectId);
      return fromJson(Map<String, dynamic>.from(raw), projectId: projectId);
    } on FormatException {
      return AgentProjectSessionData(projectId: projectId);
    }
  }

  static AgentProjectSessionData fromJson(
    Map<String, dynamic> json, {
    required String projectId,
  }) {
    final messages = <Map<String, Object?>>[];
    for (final item in json['messages'] as List? ?? const []) {
      if (item is Map) messages.add(Map<String, Object?>.from(item));
    }
    final requestRecords = <String, RequestRecord>{};
    final rawRecords = json['requestRecords'];
    if (rawRecords is Map) {
      for (final entry in rawRecords.entries) {
        final record = RequestRecord.fromJson(entry.value);
        if (record != null) requestRecords[entry.key.toString()] = record;
      }
    }
    return AgentProjectSessionData(
      projectId: projectId,
      schemaVersion: json['version'] is int ? json['version'] as int : 1,
      messages: messages,
      contextSummary: json['contextSummary'] is String
          ? json['contextSummary'] as String
          : null,
      compressedMessageCount: switch (json['compressedMessageCount']) {
        final int value when value > 0 => value,
        _ => 0,
      },
      originalSentences: [
        for (final item in json['originalSentences'] as List? ?? const [])
          ?OriginalSentenceEntry.fromJson(item),
      ],
      constraints: [
        for (final item in json['constraints'] as List? ?? const [])
          ?ConfirmedConstraint.fromJson(item),
      ],
      requestRecords: requestRecords,
      unknownBilling: [
        for (final item in json['unknownBilling'] as List? ?? const [])
          ?UnknownBillingRecord.fromJson(item),
      ],
      pendingCandidates: [
        for (final item in json['pendingCandidates'] as List? ?? const [])
          ?PendingCandidate.fromJson(item),
      ],
      workingCopy: WorkingCopyMeta.fromJson(json['workingCopy']),
      refTable: json['refTable'] is Map
          ? Map<String, Object?>.from(json['refTable'] as Map)
          : null,
      activeContext: json['activeContext'] is Map
          ? Map<String, Object?>.from(json['activeContext'] as Map)
          : null,
      workingProjectJson: json['workingProjectJson'] is Map
          ? Map<String, Object?>.from(json['workingProjectJson'] as Map)
          : null,
    );
  }
}

List<String> _stringList(Object? raw) => [
  for (final item in raw as List? ?? const [])
    if (item is String) item,
];

final _projectIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$');
final _tempNamePattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');

/// 会话持久化抽象：默认文件实现，测试与未来 SQLite 可替换。
abstract class AgentSessionStore {
  /// 读取作品会话；不存在或损坏时返回以 [projectId] 标识的空数据。
  Future<AgentProjectSessionData> read(String projectId);

  /// 原子写入作品会话。
  Future<void> write(String projectId, AgentProjectSessionData data);

  /// 彻底删除作品会话与临时暂存目录。
  Future<void> deleteForProject(String projectId);

  /// 只清理临时暂存目录，保留会话记录。
  Future<void> cleanupTempForProject(String projectId);

  Future<void> writeTemp(String projectId, String name, Uint8List bytes);

  Future<Uint8List?> readTemp(String projectId, String name);

  Future<void> removeTemp(String projectId, String name);

  Future<List<String>> listTemp(String projectId);

  /// 暂存区占用的字节数（不属于作品素材配额）。
  Future<int> tempSizeForProject(String projectId);
}

class _InvalidStoreKey implements Exception {
  const _InvalidStoreKey(this.message);
  final String message;
  @override
  String toString() => 'InvalidStoreKey: $message';
}

String _requireProjectId(String projectId) {
  if (!_projectIdPattern.hasMatch(projectId)) {
    throw _InvalidStoreKey('projectId 不合法：$projectId');
  }
  return projectId;
}

String _requireTempName(String name) {
  if (!_tempNamePattern.hasMatch(name) || name.contains('..')) {
    throw _InvalidStoreKey('暂存文件名不合法：$name');
  }
  return name;
}

/// 文件实现：`<root>/agent_sessions/<projectId>.json` 与 `<root>/agent_temp/<projectId>/`。
///
/// 只操作自己的目录，不触碰 `EditorStorage` 的 `assets/<id>/`，因此会话数据不会
/// 计入作品素材配额，也不会被作品清理逻辑误删。
class FileAgentSessionStore implements AgentSessionStore {
  FileAgentSessionStore(this.rootDirectory);

  final Directory rootDirectory;

  Directory get sessionsDirectory =>
      Directory('${rootDirectory.path}${Platform.pathSeparator}agent_sessions');

  Directory get tempRoot =>
      Directory('${rootDirectory.path}${Platform.pathSeparator}agent_temp');

  File sessionFile(String projectId) => File(
    '${sessionsDirectory.path}${Platform.pathSeparator}${_requireProjectId(projectId)}.json',
  );

  Directory tempDirectory(String projectId) => Directory(
    '${tempRoot.path}${Platform.pathSeparator}${_requireProjectId(projectId)}',
  );

  @override
  Future<AgentProjectSessionData> read(String projectId) async {
    final file = sessionFile(projectId);
    if (!await file.exists()) {
      return AgentProjectSessionData(projectId: projectId);
    }
    try {
      final source = await file.readAsString();
      return AgentProjectSessionData.decode(source, projectId: projectId);
    } on FileSystemException {
      return AgentProjectSessionData(projectId: projectId);
    }
  }

  @override
  Future<void> write(String projectId, AgentProjectSessionData data) async {
    final file = sessionFile(projectId);
    await sessionsDirectory.create(recursive: true);
    final temp = File('${file.path}.tmp');
    final payload = data.encode();
    try {
      await temp.writeAsString(payload, flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } on FileSystemException {
          // 清理失败不覆盖原始异常。
        }
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteForProject(String projectId) async {
    final file = sessionFile(projectId);
    if (await file.exists()) await file.delete();
    final tmp = File('${file.path}.tmp');
    if (await tmp.exists()) await tmp.delete();
    await cleanupTempForProject(projectId);
  }

  @override
  Future<void> cleanupTempForProject(String projectId) async {
    final dir = tempDirectory(projectId);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  @override
  Future<void> writeTemp(String projectId, String name, Uint8List bytes) async {
    final dir = tempDirectory(projectId);
    await dir.create(recursive: true);
    final safeName = _requireTempName(name);
    final target = File('${dir.path}${Platform.pathSeparator}$safeName');
    final temp = File('${target.path}.tmp');
    try {
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(target.path);
    } catch (_) {
      if (await temp.exists()) {
        try {
          await temp.delete();
        } on FileSystemException {
          // 同上：不覆盖原始异常。
        }
      }
      rethrow;
    }
  }

  @override
  Future<Uint8List?> readTemp(String projectId, String name) async {
    final safeName = _requireTempName(name);
    final file = File(
      '${tempDirectory(projectId).path}${Platform.pathSeparator}$safeName',
    );
    if (!await file.exists()) return null;
    return file.readAsBytes();
  }

  @override
  Future<void> removeTemp(String projectId, String name) async {
    final safeName = _requireTempName(name);
    final file = File(
      '${tempDirectory(projectId).path}${Platform.pathSeparator}$safeName',
    );
    if (await file.exists()) await file.delete();
  }

  @override
  Future<List<String>> listTemp(String projectId) async {
    final dir = tempDirectory(projectId);
    if (!await dir.exists()) return const [];
    final names = <String>[];
    await for (final entity in dir.list()) {
      if (entity is File && !entity.path.endsWith('.tmp')) {
        names.add(entity.uri.pathSegments.last);
      }
    }
    names.sort();
    return names;
  }

  @override
  Future<int> tempSizeForProject(String projectId) async {
    final dir = tempDirectory(projectId);
    if (!await dir.exists()) return 0;
    var total = 0;
    await for (final entity in dir.list()) {
      if (entity is File) total += await entity.length();
    }
    return total;
  }
}

/// 内存实现，供单元测试与异常路径演练使用。
class MemoryAgentSessionStore implements AgentSessionStore {
  final Map<String, String> _sessions = {};
  final Map<String, Map<String, Uint8List>> _temp = {};

  @override
  Future<AgentProjectSessionData> read(String projectId) async {
    _requireProjectId(projectId);
    final source = _sessions[projectId];
    if (source == null) return AgentProjectSessionData(projectId: projectId);
    return AgentProjectSessionData.decode(source, projectId: projectId);
  }

  @override
  Future<void> write(String projectId, AgentProjectSessionData data) async {
    _requireProjectId(projectId);
    _sessions[projectId] = data.encode();
  }

  @override
  Future<void> deleteForProject(String projectId) async {
    _requireProjectId(projectId);
    _sessions.remove(projectId);
    _temp.remove(projectId);
  }

  @override
  Future<void> cleanupTempForProject(String projectId) async {
    _requireProjectId(projectId);
    _temp.remove(projectId);
  }

  @override
  Future<void> writeTemp(String projectId, String name, Uint8List bytes) async {
    _requireProjectId(projectId);
    _requireTempName(name);
    (_temp[projectId] ??= {})[name] = Uint8List.fromList(bytes);
  }

  @override
  Future<Uint8List?> readTemp(String projectId, String name) async {
    _requireProjectId(projectId);
    final value = _temp[projectId]?[name];
    return value == null ? null : Uint8List.fromList(value);
  }

  @override
  Future<void> removeTemp(String projectId, String name) async {
    _requireProjectId(projectId);
    _temp[projectId]?.remove(name);
  }

  @override
  Future<List<String>> listTemp(String projectId) async {
    _requireProjectId(projectId);
    return (_temp[projectId]?.keys.toList() ?? <String>[])..sort();
  }

  @override
  Future<int> tempSizeForProject(String projectId) async {
    _requireProjectId(projectId);
    var total = 0;
    for (final bytes in _temp[projectId]?.values ?? const <Uint8List>[]) {
      total += bytes.length;
    }
    return total;
  }
}

/// 供辅助测试读取引用表快照的便捷方法。
EditorRefTable? decodeRefTable(Map<String, Object?>? raw) {
  if (raw == null) return null;
  try {
    return EditorRefTable.fromJson(raw);
  } on FormatException {
    return null;
  }
}

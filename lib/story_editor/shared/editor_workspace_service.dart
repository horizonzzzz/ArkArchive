// 私有字段配合命名构造参数初始化，避免把内部状态暴露为公开字段。
// ignore_for_file: prefer_initializing_formals
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview_runner/audio_feature_extractor.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/agent_session_store.dart';
import 'package:arknights_story_player/story_editor/shared/command_catalog.dart';
import 'package:arknights_story_player/story_editor/shared/editor_patch.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';

/// 会话写作者类型。手动编辑、内置 Agent 与 MCP 共享同一套写许可机制，
/// 因此接管后旧会话无法继续写入，即使版本号没有变化。
enum EditorSessionOwnerKind { manual, builtinAgent, mcp }

/// 一个编辑会话。只读会话可以并存，写会话由 [EditorWorkspaceService] 唯一发放。
class EditorSession {
  EditorSession({
    required this.id,
    required this.ownerKind,
    required this.permission,
    this.scope = const EditorScope.all(),
    this.leaseToken,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String id;
  final EditorSessionOwnerKind ownerKind;
  final SessionPermission permission;
  final EditorScope scope;
  final DateTime createdAt;

  /// 写会话的租约；只读会话为 null。被接管后保留旧值仅用于审计。
  String? leaseToken;

  /// 整会话撤销（连同读取能力一起失效）。
  bool revoked = false;

  /// 写许可被接管撤销；会话仍可读取。
  bool writeRevoked = false;

  bool get canWrite =>
      permission.canWrite && !revoked && !writeRevoked && leaseToken != null;

  Map<String, Object?> toJson() => {
    'sessionId': id,
    'ownerKind': ownerKind.name,
    'permission': permission.toJson(),
    'scope': scope.toJson(),
    'createdAt': createdAt.toIso8601String(),
    'canWrite': canWrite,
    'revoked': revoked,
    'writeRevoked': writeRevoked,
  };
}

/// 一次已提交批次的可撤销快照。撤销只恢复工作副本，不影响原作品。
class BatchUndoEntry {
  BatchUndoEntry({
    required this.sessionId,
    required this.requestId,
    required this.beforeRevision,
    required this.afterRevision,
    required this.beforeProject,
    required this.beforeRefs,
    required this.changes,
    this.isUndo = false,
  });

  final String sessionId;
  final String? requestId;
  final int beforeRevision, afterRevision;
  final EditorProject beforeProject;
  final EditorRefTable beforeRefs;
  final List<Map<String, Object?>> changes;
  final bool isUndo;
  bool consumed = false;
}

/// 批量编辑提交结果。
class PatchOutcome {
  const PatchOutcome({
    required this.applied,
    required this.dryRun,
    required this.revision,
    required this.project,
    required this.refs,
    required this.tempRefs,
    required this.attachedAssets,
    required this.warnings,
    required this.changes,
    required this.affectedRefs,
    required this.affectedScenes,
    required this.removedRefs,
    required this.diff,
    this.replayed = false,
  });

  final bool applied, dryRun, replayed;
  final int revision;
  final EditorProject project;
  final EditorRefTable refs;
  final Map<String, String> tempRefs;
  final Map<String, EditorAsset> attachedAssets;
  final List<String> warnings;
  final List<Map<String, Object?>> changes;
  final List<String> affectedRefs, affectedScenes, removedRefs;
  final Map<String, Object?> diff;

  Map<String, Object?> toJson() => {
    'applied': applied,
    'dryRun': dryRun,
    'replayed': replayed,
    'revision': revision,
    'tempRefs': tempRefs,
    'attachedAssets': [
      for (final asset in attachedAssets.values)
        {'key': asset.key, 'name': asset.name, 'bytes': asset.bytes.length},
    ],
    'warnings': warnings,
    'changes': changes,
    'affectedRefs': affectedRefs,
    'affectedScenes': affectedScenes,
    'removedRefs': removedRefs,
    'diff': diff,
  };
}

/// 只读视图结果。`items` 的行号与源码行号一一对应，跨行指令占据多行。
class StoryReadResult {
  const StoryReadResult({
    required this.view,
    required this.revision,
    required this.items,
    this.source,
    this.nextCursor,
    this.lineMap = const [],
    this.branches = const [],
    this.inherited = const [],
    this.activeContext,
    this.compareRevision,
    this.note = '',
  });

  final String view;
  final int revision;
  final List<Map<String, Object?>> items;
  final String? source;
  final int? nextCursor;
  final List<Map<String, Object?>> lineMap;
  final List<Map<String, Object?>> branches;
  final List<Map<String, Object?>> inherited;
  final Map<String, Object?>? activeContext;
  final int? compareRevision;
  final String note;

  Map<String, Object?> toJson() => {
    'view': view,
    'revision': revision,
    'items': items,
    if (source != null) 'source': source,
    'nextCursor': nextCursor,
    if (lineMap.isNotEmpty) 'lineMap': lineMap,
    if (branches.isNotEmpty) 'branches': branches,
    if (inherited.isNotEmpty) 'inherited': inherited,
    if (activeContext != null) 'activeContext': activeContext,
    'compareRevision': compareRevision,
    if (note.isNotEmpty) 'note': note,
  };
}

class SourceReadResult {
  const SourceReadResult({
    required this.ref,
    required this.name,
    required this.mediaType,
    required this.purpose,
    required this.sizeBytes,
    this.text,
    this.targetSceneRef,
    this.targetBeatRef,
    this.originalSentence = '',
    this.confirmedText = '',
    this.note = '',
  });

  final String ref, name, mediaType, purpose;
  final int sizeBytes;
  final String? text, targetSceneRef, targetBeatRef;
  final String originalSentence, confirmedText, note;

  Map<String, Object?> toJson() => {
    'attachmentRef': ref,
    'name': name,
    'mediaType': mediaType,
    'purpose': purpose,
    'sizeBytes': sizeBytes,
    'targetSceneRef': targetSceneRef,
    'targetBeatRef': targetBeatRef,
    'originalSentence': originalSentence,
    'confirmedText': confirmedText,
    'note': note,
    if (text != null) 'text': text,
  };
}

/// 素材候选的真实可用状态。`online` 表示目录里有、本地还没缓存。
class AssetCandidate {
  const AssetCandidate({
    required this.key,
    required this.name,
    required this.kind,
    required this.source,
    required this.status,
    this.sizeBytes,
    this.width,
    this.height,
    this.mime = '',
    this.uri,
    this.note = '',
    this.category = '',
    this.semanticLabel = '',
    this.summary = '',
    this.tags = const [],
    this.scriptCount,
  });

  final String key, name, kind, source, status;
  final int? sizeBytes, width, height;
  final String mime;
  final String? uri;
  final String note;
  final String category, semanticLabel, summary;
  final List<String> tags;
  final int? scriptCount;

  Map<String, Object?> toJson() => {
    'key': key,
    'name': name,
    'kind': kind,
    'source': source,
    'status': status,
    'sizeBytes': sizeBytes,
    'width': width,
    'height': height,
    'mime': mime,
    if (uri != null) 'uri': uri,
    if (note.isNotEmpty) 'note': note,
    if (category.isNotEmpty) 'category': category,
    if (semanticLabel.isNotEmpty && semanticLabel != name)
      'semanticLabel': semanticLabel,
    if (summary.isNotEmpty) 'summary': summary,
    if (tags.isNotEmpty) 'tags': tags,
    if (scriptCount != null) 'scriptCount': scriptCount,
  };
}

class AssetSearchResult {
  const AssetSearchResult({
    required this.items,
    this.note = '',
    this.totalCount,
    this.nextCursor,
    this.categories = const {},
  });

  final List<AssetCandidate> items;
  final String note;
  final int? totalCount, nextCursor;
  final Map<String, int> categories;

  Map<String, Object?> toJson() => {
    'items': [for (final item in items) item.toJson()],
    if (note.isNotEmpty) 'note': note,
    if (totalCount != null) 'totalCount': totalCount,
    if (nextCursor != null) 'nextCursor': nextCursor,
    if (categories.isNotEmpty) 'categories': categories,
  };
}

class AssetImportResult {
  const AssetImportResult({
    required this.assetKey,
    required this.name,
    required this.extension,
    required this.sizeBytes,
    required this.reused,
    required this.width,
    required this.height,
  });

  final String assetKey, name, extension;
  final int sizeBytes;
  final bool reused;
  final int width, height;

  Map<String, Object?> toJson() => {
    'assetKey': assetKey,
    'name': name,
    'extension': extension,
    'sizeBytes': sizeBytes,
    'reused': reused,
    'width': width,
    'height': height,
  };
}

class StoryValidateResult {
  const StoryValidateResult({
    required this.ok,
    required this.revision,
    required this.issues,
    required this.missingAssets,
    required this.branches,
    required this.sizes,
  });

  final bool ok;
  final int revision;
  final List<Map<String, Object?>> issues;
  final List<Map<String, Object?>> missingAssets;
  final List<Map<String, Object?>> branches;
  final Map<String, Object?> sizes;

  Map<String, Object?> toJson() => {
    'ok': ok,
    'revision': revision,
    'issues': issues,
    'missingAssets': missingAssets,
    'branches': branches,
    'sizes': sizes,
  };
}

class MergeResult {
  const MergeResult({
    required this.project,
    required this.revision,
    required this.snapshotName,
  });

  final EditorProject project;
  final int revision;
  final String snapshotName;
}

/// 作品存取抽象。测试用内存实现，生产用 [EditorStorageWorkspaceRepository]。
abstract class EditorWorkspaceRepository {
  Future<List<EditorProject>> listProjects();
  Future<EditorProject?> load(String id);
  Future<void> save(EditorProject project);
  Future<void> delete(String id);
}

class EditorStorageWorkspaceRepository implements EditorWorkspaceRepository {
  EditorStorageWorkspaceRepository(this.storage);

  final EditorStorage storage;

  @override
  Future<List<EditorProject>> listProjects() => storage.list();

  @override
  Future<EditorProject?> load(String id) async {
    for (final project in await storage.list()) {
      if (project.id == id) return project;
    }
    return null;
  }

  @override
  Future<void> save(EditorProject project) => storage.save(project);

  @override
  Future<void> delete(String id) => storage.delete(id);
}

/// 共享编辑工作区：会话、工作副本、引用表、暂存素材与交付规则。
class EditorWorkspaceService {
  EditorWorkspaceService._({
    required this.projectId,
    required this.sessionStore,
    required this.repository,
    required EditorProject project,
    required EditorRefTable refs,
    required int revision,
    required String baseFingerprint,
    DateTime? baseUpdatedAt,
    required Map<int, ({EditorProject project, EditorRefTable refs})> snapshots,
    required Map<String, RequestRecord> requestRecords,
    required List<OriginalSentenceEntry> originalSentences,
    required List<UnknownBillingRecord> unknownBilling,
    required List<PendingCandidate> pendingCandidates,
    required List<EditorAttachment> attachments,
    required this.assetLimitProvider,
    required Map<String, EditorAsset> stagedAssets,
    String? activeConversationId,
    List<AgentConversationSummary> conversations = const [],
    EditorMaterialIndex? materialIndex,
    MediaCatalog? catalog,
    AudioFeatureExtractor audioFeatureExtractor = const AudioFeatureExtractor(),
    bool dirty = false,
  }) : _project = project,
       _refs = refs,
       _revision = revision,
       _baseFingerprint = baseFingerprint,
       _baseUpdatedAt = baseUpdatedAt,
       _snapshots = snapshots,
       requestRecords = requestRecords,
       originalSentences = originalSentences,
       unknownBilling = unknownBilling,
       pendingCandidates = pendingCandidates,
       attachments = attachments,
       _stagedAssets = stagedAssets,
       _materialIndex = materialIndex,
       _catalog = catalog,
       _audioFeatureExtractor = audioFeatureExtractor,
       _dirty = dirty {
    _activeConversationId = activeConversationId;
    _conversations = List.of(conversations);
    _sortConversationsByUpdatedAt();
  }

  void _sortConversationsByUpdatedAt() {
    final indexed = _conversations.indexed.toList();
    indexed.sort((a, b) {
      final byTime = b.$2.updatedAt.compareTo(a.$2.updatedAt);
      return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
    });
    _conversations = [for (final entry in indexed) entry.$2];
  }

  /// 打开工作区：优先恢复未交付的工作副本；无法恢复时以 [project] 为基线新建。
  static Future<EditorWorkspaceService> open({
    required EditorProject project,
    required AgentSessionStore sessionStore,
    EditorWorkspaceRepository? repository,
    int Function()? assetLimitProvider,
    List<EditorAttachment> attachments = const [],
    EditorMaterialIndex? materialIndex,
    MediaCatalog? catalog,
    AudioFeatureExtractor audioFeatureExtractor = const AudioFeatureExtractor(),
  }) async {
    final data = await sessionStore.read(project.id);
    final staged = <String, EditorAsset>{};
    for (final name in await sessionStore.listTemp(project.id)) {
      if (!name.startsWith('staged_') || !name.endsWith('.json')) continue;
      final bytes = await sessionStore.readTemp(project.id, name);
      if (bytes == null) continue;
      try {
        final raw = jsonDecode(utf8.decode(bytes));
        if (raw is! Map) continue;
        final asset = EditorAsset.create(
          raw['name'] as String,
          base64Decode(raw['data'] as String),
          width: raw['width'] as int,
          height: raw['height'] as int,
        );
        staged[asset.key] = asset;
      } on FormatException {
        // 暂存物损坏只影响未提交素材，忽略即可。
      } on TypeError {
        // 同上。
      }
    }
    var revision = 0;
    var baseFingerprint = _fingerprint(project);
    DateTime? baseUpdatedAt = project.updatedAt;
    var dirty = false;
    if (data.workingCopy != null &&
        data.workingCopy!.sourceProjectId == project.id) {
      // 实时直改模式下 EditorStorage 中的作品是唯一真源，这里只延续版本号等
      // 会话元信息，绝不用磁盘旧副本反向覆盖调用方传入的最新作品。
      revision = data.workingCopy!.revision;
      dirty = data.workingCopy!.dirty;
    }
    var refs = EditorRefTable.fromProject(project);
    if (data.refTable != null) {
      try {
        final candidate = EditorRefTable.fromJson(
          Map<String, dynamic>.from(data.refTable!),
          project: project,
        );
        if (candidate.matches(project)) refs = candidate;
      } on FormatException {
        // 引用表损坏或与当前作品结构不匹配时重新分配。
      } on TypeError {
        // 引用表字段类型异常时同上，回退为新生成的引用表。
      }
    }
    return EditorWorkspaceService._(
      projectId: project.id,
      sessionStore: sessionStore,
      repository: repository,
      project: project,
      refs: refs,
      revision: revision,
      baseFingerprint: baseFingerprint,
      baseUpdatedAt: baseUpdatedAt,
      snapshots: {
        0: (project: project, refs: refs.clone()),
        if (revision > 0) revision: (project: project, refs: refs.clone()),
      },
      requestRecords: data.requestRecords,
      originalSentences: data.originalSentences,
      unknownBilling: data.unknownBilling,
      pendingCandidates: data.pendingCandidates,
      attachments: List<EditorAttachment>.of(attachments),
      assetLimitProvider: assetLimitProvider,
      stagedAssets: staged,
      materialIndex: materialIndex,
      catalog: catalog,
      audioFeatureExtractor: audioFeatureExtractor,
      activeConversationId: data.activeConversationId,
      conversations: data.conversations,
      dirty: dirty,
    );
  }

  final String projectId;
  final AgentSessionStore sessionStore;
  final EditorWorkspaceRepository? repository;
  final List<EditorAttachment> attachments;
  final Map<String, RequestRecord> requestRecords;
  final List<OriginalSentenceEntry> originalSentences;
  final List<UnknownBillingRecord> unknownBilling;
  final List<PendingCandidate> pendingCandidates;

  EditorProject _project;
  EditorRefTable _refs;
  int _revision;
  String _baseFingerprint;
  DateTime? _baseUpdatedAt;
  final Map<int, ({EditorProject project, EditorRefTable refs})> _snapshots;
  final int Function()? assetLimitProvider;
  int get _assetLimit => assetLimitProvider?.call() ?? maxProjectBytes;
  final Map<String, EditorAsset> _stagedAssets;
  final Map<String, EditorSession> _sessions = {};
  final List<BatchUndoEntry> _batches = [];
  final EditorMaterialIndex? _materialIndex;
  final MediaCatalog? _catalog;
  final AudioFeatureExtractor _audioFeatureExtractor;

  String? _activeConversationId;
  List<AgentConversationSummary> _conversations = [];

  /// 当前会话快照；只读视图可回显给 Agent，避免它猜测用户正在看哪里。
  EditorActiveContext? activeContext;

  String? _writerSessionId;
  String? _writerLease;
  bool _dirty;
  final _random = Random.secure();

  EditorProject get project => _project;
  EditorRefTable get refs => _refs;
  EditorMaterialIndex? get materialIndex => _materialIndex;
  MediaCatalog? get catalog => _catalog;
  int get revision => _revision;
  bool get dirty => _dirty;
  String get baseFingerprint => _baseFingerprint;
  DateTime? get baseUpdatedAt => _baseUpdatedAt;
  List<EditorSession> get sessions => List.unmodifiable(_sessions.values);
  EditorSession? get currentWriter =>
      _writerSessionId == null ? null : _sessions[_writerSessionId];
  Map<String, EditorAsset> get stagedAssets => Map.unmodifiable(_stagedAssets);
  List<String> get stagedAssetKeys => _stagedAssets.keys.toList()..sort();
  List<BatchUndoEntry> get batches => List.unmodifiable(_batches);
  String? get activeConversationId => _activeConversationId;
  List<AgentConversationSummary> get conversations =>
      List.unmodifiable(_conversations);

  EditorSession? sessionFor(String sessionId) => _sessions[sessionId];

  /// 打开会话。只读会话可并存；已有写者时返回 PERMISSION_DENIED，须显式接管。
  EditorSession openSession({
    required EditorSessionOwnerKind ownerKind,
    SessionPermission permission = const SessionPermission.readOnly(),
    EditorScope scope = const EditorScope.all(),
  }) {
    if (permission.canWrite) {
      if (_writerSessionId != null) {
        throw const EditorToolError(
          code: EditorToolError.permissionDenied,
          message: '已存在写会话，不能同时授予第二个写许可',
          suggestedAction: '调用 takeover 显式接管后，旧会话的写许可会立即失效',
        );
      }
      return _issueWriter(ownerKind, permission, scope);
    }
    final session = EditorSession(
      id: _newSessionId(),
      ownerKind: ownerKind,
      permission: permission,
      scope: scope,
    );
    _sessions[session.id] = session;
    return session;
  }

  EditorSession _issueWriter(
    EditorSessionOwnerKind ownerKind,
    SessionPermission permission,
    EditorScope scope,
  ) {
    final session = EditorSession(
      id: _newSessionId(),
      ownerKind: ownerKind,
      permission: permission,
      scope: scope,
      leaseToken: _newLease(),
    );
    _sessions[session.id] = session;
    _writerSessionId = session.id;
    _writerLease = session.leaseToken;
    return session;
  }

  /// 接管写入权。旧写会话立即失去写许可，即使版本号未变化，其迟到请求也会
  /// 因租约不匹配返回 SESSION_REVOKED。
  EditorSession takeover({
    required EditorSessionOwnerKind ownerKind,
    SessionPermission permission = const SessionPermission.readWrite(),
    EditorScope scope = const EditorScope.all(),
  }) {
    if (!permission.canWrite) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '接管会话必须授予 readWrite 权限',
      );
    }
    final previous = _writerSessionId;
    if (previous != null) {
      final session = _sessions[previous];
      if (session != null) {
        session.writeRevoked = true;
        session.leaseToken = null;
      }
    }
    _batches.removeWhere((entry) => false);
    return _issueWriter(ownerKind, permission, scope);
  }

  /// 撤销整个会话的读写能力。
  void revokeSession(String sessionId) {
    final session = _requireSession(sessionId);
    session.revoked = true;
    session.writeRevoked = true;
    session.leaseToken = null;
    if (_writerSessionId == sessionId) {
      _writerSessionId = null;
      _writerLease = null;
    }
  }

  EditorSession _requireSession(String sessionId) {
    final session = _sessions[sessionId];
    if (session == null || session.revoked) {
      throw const EditorToolError(
        code: EditorToolError.sessionRevoked,
        message: '会话不存在或已被撤销',
        suggestedAction: '重新打开会话并重新读取当前版本',
      );
    }
    return session;
  }

  /// 写请求的前置校验顺序：租约 → 版本。接管后的旧请求必须被拒绝，
  /// 不能因为版本恰好未变化而放行。
  EditorSession _requireWriter(String sessionId, String leaseToken) {
    final session = _requireSession(sessionId);
    if (!session.permission.canWrite) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '当前会话是只读会话',
        suggestedAction: '由用户确认后调用 takeover 获取写许可',
      );
    }
    if (session.writeRevoked ||
        _writerSessionId != sessionId ||
        _writerLease == null ||
        leaseToken != _writerLease ||
        session.leaseToken != _writerLease) {
      throw const EditorToolError(
        code: EditorToolError.sessionRevoked,
        message: '会话写许可已失效（可能已被其他会话接管）',
        retryable: true,
        suggestedAction: '重新调用 takeover 或让用户回到编辑器继续',
      );
    }
    return session;
  }

  /// 应用一批结构化编辑。`dryRun` 只在内存副本上校验并返回差异。
  Future<PatchOutcome> applyPatch({
    required String sessionId,
    required String leaseToken,
    required int baseRevision,
    required List<Map<String, Object?>> operations,
    String? requestId,
    bool dryRun = false,
  }) async {
    final session = _requireWriter(sessionId, leaseToken);
    final hash = _requestHash(sessionId, baseRevision, dryRun, operations);
    if (requestId != null && !dryRun) {
      final existing = requestRecords[requestId];
      if (existing != null) {
        if (existing.requestHash != hash) {
          throw EditorToolError(
            code: EditorToolError.requestIdConflict,
            message: 'requestId 已用于另一份请求内容',
            details: {
              'requestId': requestId,
              'recordedRevision': existing.revision,
            },
            suggestedAction: '换一个新的 requestId，或原样重试上一次请求',
          );
        }
        return _replayOutcome(existing);
      }
    }
    if (baseRevision != _revision) {
      throw EditorToolError(
        code: EditorToolError.revisionConflict,
        message: '工作副本已更新，基线版本 $baseRevision 已过期',
        retryable: true,
        details: {
          'currentRevision': _revision,
          'requestedRevision': baseRevision,
        },
        suggestedAction: '重新调用 story_read 获取最新结构与引用后再提交',
      );
    }
    final available = _availableAssets();
    final attachmentKeys = {
      for (final entry in _validAttachmentAssets().entries)
        entry.key: entry.value.key,
    };
    final result = EditorPatch.apply(
      project: _project,
      refs: _refs,
      operations: operations,
      dryRun: dryRun,
      scope: session.scope,
      assetLimit: _assetLimit,
      stagedAssets: _stagedAssets,
      availableAssets: available,
      attachmentAssetKeys: attachmentKeys,
    );
    _checkScopeResult(session.scope, result);
    if (dryRun) {
      return PatchOutcome(
        applied: false,
        dryRun: true,
        revision: _revision,
        project: result.project,
        refs: result.refs,
        tempRefs: result.tempRefs,
        attachedAssets: result.attachedAssets,
        warnings: result.warnings,
        changes: result.changes,
        affectedRefs: result.affectedRefs,
        affectedScenes: result.affectedScenes,
        removedRefs: result.removedRefs,
        diff: Map<String, Object?>.from(result.diff),
      );
    }

    final beforeProject = _project;
    final beforeRefs = _refs.clone();
    final beforeRevision = _revision;
    _project = result.project;
    _refs = result.refs;
    _revision = beforeRevision + 1;
    _dirty = true;
    _snapshots[_revision] = (project: _project, refs: _refs.clone());
    if (_snapshots.length > 20) {
      final oldest = _snapshots.keys.reduce(min);
      if (oldest != 0) _snapshots.remove(oldest);
    }
    for (final key in result.attachedAssets.keys) {
      if (_stagedAssets.containsKey(key)) {
        _stagedAssets.remove(key);
        await _removeStagedFile(key);
      }
    }
    final entry = BatchUndoEntry(
      sessionId: sessionId,
      requestId: requestId,
      beforeRevision: beforeRevision,
      afterRevision: _revision,
      beforeProject: beforeProject,
      beforeRefs: beforeRefs,
      changes: result.changes,
    );
    _batches.add(entry);
    final outcome = PatchOutcome(
      applied: true,
      dryRun: false,
      revision: _revision,
      project: _project,
      refs: _refs,
      tempRefs: result.tempRefs,
      attachedAssets: result.attachedAssets,
      warnings: result.warnings,
      changes: result.changes,
      affectedRefs: result.affectedRefs,
      affectedScenes: result.affectedScenes,
      removedRefs: result.removedRefs,
      diff: Map<String, Object?>.from(result.diff),
    );
    if (requestId != null) {
      requestRecords[requestId] = RequestRecord(
        requestId: requestId,
        requestHash: hash,
        resultSummary:
            '版本 $_revision：${result.changes.length} 个操作，${result.affectedScenes.length} 幕受影响',
        revision: _revision,
        createdAt: DateTime.now(),
        result: _outcomeRecord(outcome),
      );
    }
    await _persist();
    return outcome;
  }

  /// 撤销最近一个批次。`restrictToSession` 保持为 true 时，MCP 只能撤回
  /// 自己提交的批次，不能触碰用户手动编辑或其他 Agent 的提交。
  Future<PatchOutcome> undoLastBatch({
    required String sessionId,
    int? expectedBaseRevision,
    bool restrictToSession = true,
  }) async {
    final session = _requireSession(sessionId);
    if (!session.permission.canWrite || session.writeRevoked) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '只读或已失去写许可的会话不能撤销批次',
      );
    }
    if (_writerSessionId != null && _writerSessionId != sessionId) {
      throw const EditorToolError(
        code: EditorToolError.sessionRevoked,
        message: '当前会话不是唯一写者，不能撤销批次',
      );
    }
    if (expectedBaseRevision != null && expectedBaseRevision != _revision) {
      throw EditorToolError(
        code: EditorToolError.revisionConflict,
        message: '期望版本 $expectedBaseRevision 与当前版本 $_revision 不一致',
        retryable: true,
        details: {'currentRevision': _revision},
      );
    }
    BatchUndoEntry? latest;
    for (final entry in _batches.reversed) {
      if (entry.consumed) continue;
      latest = entry;
      break;
    }
    if (latest == null) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '没有可撤销的批次',
        suggestedAction: '只有最近一次已提交批次可撤销；如需改回更早状态请重新读取并提交',
      );
    }
    if (latest.isUndo) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '最近一次操作已是撤销，不能连续撤销',
        suggestedAction: '如需恢复撤销前内容，请重新读取当前版本并提交新批次',
      );
    }
    if ((restrictToSession && latest.sessionId != sessionId) ||
        latest.afterRevision != _revision) {
      final message = latest.afterRevision != _revision
          ? '最近一次可撤销批次版本为 ${latest.afterRevision}，但当前版本已推进至 $_revision，中间已有其他编辑或用户手动修改，不能越过后续修改撤销'
          : '最近一次编辑来自其他会话，中间存在其他编辑或用户手动修改，不能越过后续修改撤销';
      throw EditorToolError(
        code: EditorToolError.revisionConflict,
        message: message,
        retryable: false,
        details: {
          'currentRevision': _revision,
          'latestBatchRevision': latest.afterRevision,
          'latestBatchSessionId': latest.sessionId,
        },
        suggestedAction: '请重新调用 story_read 获取当前版本后再决定后续修改',
      );
    }
    final target = latest;
    final beforeRevision = _revision;
    final beforeProject = _project;
    final beforeRefs = _refs.clone();
    _project = target.beforeProject;
    _refs = target.beforeRefs;
    _revision = beforeRevision + 1;
    _dirty = true;
    target.consumed = true;
    _snapshots[_revision] = (project: _project, refs: _refs.clone());
    final changes = <Map<String, Object?>>[
      {
        'op': 'undo',
        'restoredRevision': target.beforeRevision,
        'undoneRevision': target.afterRevision,
        'requestId': target.requestId,
      },
    ];
    _batches.add(
      BatchUndoEntry(
        sessionId: sessionId,
        requestId: null,
        beforeRevision: beforeRevision,
        afterRevision: _revision,
        beforeProject: beforeProject,
        beforeRefs: beforeRefs,
        changes: changes,
        isUndo: true,
      ),
    );
    await _persist();
    return PatchOutcome(
      applied: true,
      dryRun: false,
      revision: _revision,
      project: _project,
      refs: _refs,
      tempRefs: const {},
      attachedAssets: const {},
      warnings: const [],
      changes: changes,
      affectedRefs: const [],
      affectedScenes: const [],
      removedRefs: const [],
      diff: {'dryRun': false, 'opCount': 1, 'changes': changes},
    );
  }

  Future<StoryReadResult> storyRead({
    String? sessionId,
    String view = 'outline',
    String? ref,
    EditorScope? scope,
    int? cursor,
    int? limit,
    int? compareRevision,
  }) async {
    if (sessionId != null) _requireSession(sessionId);
    final pageSize = (limit ?? 50).clamp(1, 200);
    final offset = (cursor ?? 0).clamp(0, 1 << 30);
    final effectiveScope = scope;
    final active = activeContext;
    switch (view) {
      case 'outline':
        final items = <Map<String, Object?>>[];
        final compiled = _project.compile();
        for (final (s, scene) in _project.scenes.indexed) {
          final sceneRef = _refs.sceneRefAt(s);
          if (sceneRef == null) continue;
          if (effectiveScope != null &&
              !effectiveScope.allows(_refs, sceneRef)) {
            continue;
          }
          final beats = <Map<String, Object?>>[];
          for (final (b, beat) in scene.beats.indexed) {
            final beatRef = _refs.beatRefAt(s, b);
            if (beatRef == null) continue;
            if (effectiveScope != null &&
                !effectiveScope.allows(_refs, beatRef)) {
              continue;
            }
            beats.add({
              'beatRef': beatRef,
              'title': beat.title,
              'leadLine': beat.leadLine,
              'commandCount': beat.commands.length,
              'hasAudio': beat.hasAudio,
              'hasFx': beat.hasFx,
              'hasBranch': beat.hasBranch,
            });
          }
          items.add({
            'sceneRef': sceneRef,
            'index': s,
            'title': scene.title,
            'marker': scene.marker.isNotEmpty ? scene.marker.toJson() : null,
            'beats': beats,
            'commandCount': compiled.ranges[(s, 0)] != null
                ? compiled.ranges[(s, scene.beats.length - 1)]!.$2 -
                      compiled.ranges[(s, 0)]!.$1
                : 0,
          });
        }
        final page = _page(items, offset, pageSize);
        return StoryReadResult(
          view: view,
          revision: _revision,
          items: page.$1,
          nextCursor: page.$2,
          activeContext: active?.toJson(),
        );
      case 'detail':
        final items = _detailItems(ref, effectiveScope);
        final page = _page(items, offset, pageSize);
        return StoryReadResult(
          view: view,
          revision: _revision,
          items: page.$1,
          nextCursor: page.$2,
          branches: _branchAnalysis(),
          inherited: _inheritanceRows(),
          activeContext: active?.toJson(),
        );
      case 'source':
        final compiled = _project.compile();
        final lines = _lineMap();
        return StoryReadResult(
          view: view,
          revision: _revision,
          items: const [],
          source: compiled.source,
          lineMap: _page(lines, offset, pageSize).$1,
          nextCursor: _page(lines, offset, pageSize).$2,
          activeContext: active?.toJson(),
          note: '行号基于实际源码；跨行指令占据多行，raw 指令标为 original，结构化指令标为 compiled。',
        );
      case 'diff':
        final items = _diffItems(compareRevision);
        final page = _page(items, offset, pageSize);
        return StoryReadResult(
          view: view,
          revision: _revision,
          items: page.$1,
          nextCursor: page.$2,
          compareRevision: compareRevision,
          activeContext: active?.toJson(),
        );
      default:
        throw EditorToolError(
          code: EditorToolError.invalidOperation,
          message: '未知视图：$view',
          suggestedAction: 'view 只能是 outline / detail / source / diff',
        );
    }
  }

  List<Map<String, Object?>> _detailItems(String? ref, EditorScope? scope) {
    if (ref != null && ref.trim().isNotEmpty) {
      final sceneIndex = _refs.sceneIndex(ref);
      if (sceneIndex != null) {
        if (scope != null && !scope.allows(_refs, ref)) return const [];
        return [_sceneDetail(sceneIndex)];
      }
      final beat = _refs.beatLocation(ref);
      if (beat != null) {
        if (scope != null && !scope.allows(_refs, ref)) return const [];
        return [_beatDetail(beat.scene, beat.beat)];
      }
      final command = _refs.commandLocation(ref);
      if (command != null) {
        if (scope != null && !scope.allows(_refs, ref)) return const [];
        return [_commandDetail(command.scene, command.beat, command.command)];
      }
      throw EditorToolError(
        code: EditorToolError.staleReference,
        message: '引用 $ref 不存在或已失效',
        location: ref,
        suggestedAction: '重新调用 story_read 的 outline 视图获取最新引用',
      );
    }
    final items = <Map<String, Object?>>[];
    for (final (s, _) in _project.scenes.indexed) {
      final sceneRef = _refs.sceneRefAt(s);
      if (sceneRef == null) continue;
      if (scope != null && !scope.allows(_refs, sceneRef)) continue;
      items.add(_sceneDetail(s));
    }
    return items;
  }

  Map<String, Object?> _sceneDetail(int sceneIndex) {
    final scene = _project.scenes[sceneIndex];
    final sceneRef = _refs.sceneRefAt(sceneIndex)!;
    return {
      'kind': 'scene',
      'sceneRef': sceneRef,
      'index': sceneIndex,
      'title': scene.title,
      'marker': scene.marker.isNotEmpty ? scene.marker.toJson() : null,
      'beats': [
        for (final (b, _) in scene.beats.indexed) _beatDetail(sceneIndex, b),
      ],
    };
  }

  Map<String, Object?> _beatDetail(int sceneIndex, int beatIndex) {
    final scene = _project.scenes[sceneIndex];
    final beat = scene.beats[beatIndex];
    final sceneRef = _refs.sceneRefAt(sceneIndex)!;
    final beatRef = _refs.beatRefAt(sceneIndex, beatIndex)!;
    final inherited = _inheritedFor(sceneIndex, beatIndex);
    return {
      'kind': 'beat',
      'sceneRef': sceneRef,
      'beatRef': beatRef,
      'index': beatIndex,
      'title': beat.title,
      'sceneTitle': scene.title,
      'leadLine': beat.leadLine,
      'marker': beat.marker.isNotEmpty ? beat.marker.toJson() : null,
      'estimatedSeconds': beat.estimatedSeconds,
      if (inherited.isNotEmpty) 'inherited': inherited,
      'commands': [
        for (final (c, _) in beat.commands.indexed)
          _commandMap(sceneIndex, beatIndex, c),
      ],
    };
  }

  Map<String, Object?> _commandDetail(int s, int b, int c) {
    final scene = _project.scenes[s];
    final beat = scene.beats[b];
    final command = beat.commands[c];
    return {
      'kind': 'command',
      'sceneRef': _refs.sceneRefAt(s),
      'beatRef': _refs.beatRefAt(s, b),
      ..._commandMap(s, b, c),
      'sceneTitle': scene.title,
      'beatTitle': beat.title,
      'raw': command.raw,
      'source': command.source,
    };
  }

  Map<String, Object?> _commandMap(int s, int b, int c) {
    final command = _project.scenes[s].beats[b].commands[c];
    final ref = _refs.commandRefAt(s, b, c);
    final definition = CommandCatalog.instance.command(command.tag);
    return {
      'commandRef': ref,
      'tag': command.tag,
      'args': command.args,
      'isRaw': command.raw != null,
      'isUnknown': definition == null,
      'support': definition?.support.name ?? 'rawOnly',
      'source': command.raw != null ? 'original' : 'compiled',
    };
  }

  List<Map<String, Object?>> _lineMap() {
    final rows = <Map<String, Object?>>[];
    var line = 1;
    for (final (s, scene) in _project.scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        for (final (c, command) in beat.commands.indexed) {
          final source = command.source;
          final count =
              command.raw == null && !source.contains(RegExp(r'[\r\n]'))
              ? 1
              : const LineSplitter().convert(source).length;
          final end = line + count - 1;
          rows.add({
            'sceneRef': _refs.sceneRefAt(s),
            'beatRef': _refs.beatRefAt(s, b),
            'commandRef': _refs.commandRefAt(s, b, c),
            'tag': command.tag,
            'startLine': line,
            'endLine': end,
            'lineCount': count,
            'source': command.raw != null ? 'original' : 'compiled',
            'location': '${scene.title} / ${beat.title} / 指令 ${c + 1}',
          });
          line = end + 1;
        }
      }
    }
    return rows;
  }

  List<Map<String, Object?>> _diffItems(int? compareRevision) {
    final baseRevision = compareRevision ?? 0;
    if (baseRevision == _revision) return const [];
    final before = _snapshots[baseRevision];
    if (before == null) {
      final available = _snapshots.keys.toList()..sort();
      throw EditorToolError(
        code: EditorToolError.invalidOperation,
        message: available.isEmpty
            ? '找不到版本 $baseRevision 的快照（当前没有可用快照）'
            : '找不到版本 $baseRevision 的快照（可用版本：${available.join(', ')}）',
        details: {'available': available},
        suggestedAction: '使用当前保留的版本号，或省略 compareRevision 与初始版本比较',
      );
    }
    final beforeProject = before.project;
    final beforeRefs = before.refs;
    final items = <Map<String, Object?>>[];
    final sceneCount = max(beforeProject.scenes.length, _project.scenes.length);
    for (var s = 0; s < sceneCount; s++) {
      final beforeScene = s < beforeProject.scenes.length
          ? beforeProject.scenes[s]
          : null;
      final afterScene = s < _project.scenes.length ? _project.scenes[s] : null;
      final beforeRef = s < beforeProject.scenes.length
          ? beforeRefs.sceneRefAt(s)
          : null;
      final afterRef = s < _project.scenes.length ? _refs.sceneRefAt(s) : null;
      if (beforeScene == null && afterScene != null) {
        items.add({
          'kind': 'added',
          'ref': afterRef,
          'location': afterScene.title,
          'after': afterScene.title,
        });
      } else if (beforeScene != null && afterScene == null) {
        items.add({
          'kind': 'removed',
          'ref': beforeRef,
          'location': beforeScene.title,
          'before': beforeScene.title,
        });
      } else if (beforeScene != null && afterScene != null) {
        if (beforeScene.title != afterScene.title) {
          items.add({
            'kind': 'changed',
            'ref': afterRef,
            'location': afterScene.title,
            'field': 'title',
            'before': beforeScene.title,
            'after': afterScene.title,
          });
        }
        final beatCount = max(
          beforeScene.beats.length,
          afterScene.beats.length,
        );
        for (var b = 0; b < beatCount; b++) {
          final beforeBeat = b < beforeScene.beats.length
              ? beforeScene.beats[b]
              : null;
          final afterBeat = b < afterScene.beats.length
              ? afterScene.beats[b]
              : null;
          final beforeBeatRef = b < beforeScene.beats.length
              ? beforeRefs.beatRefAt(s, b)
              : null;
          final afterBeatRef = b < afterScene.beats.length
              ? _refs.beatRefAt(s, b)
              : null;
          if (beforeBeat == null && afterBeat != null) {
            items.add({
              'kind': 'added',
              'ref': afterBeatRef,
              'location': '${afterScene.title} / ${afterBeat.title}',
              'after': afterBeat.title,
            });
          } else if (beforeBeat != null && afterBeat == null) {
            items.add({
              'kind': 'removed',
              'ref': beforeBeatRef,
              'location': '${beforeScene.title} / ${beforeBeat.title}',
              'before': beforeBeat.title,
            });
          } else if (beforeBeat != null && afterBeat != null) {
            if (beforeBeat.title != afterBeat.title) {
              items.add({
                'kind': 'changed',
                'ref': afterBeatRef,
                'location': '${afterScene.title} / ${afterBeat.title}',
                'field': 'title',
                'before': beforeBeat.title,
                'after': afterBeat.title,
              });
            }
            final commandCount = max(
              beforeBeat.commands.length,
              afterBeat.commands.length,
            );
            for (var c = 0; c < commandCount; c++) {
              final beforeCommand = c < beforeBeat.commands.length
                  ? beforeBeat.commands[c]
                  : null;
              final afterCommand = c < afterBeat.commands.length
                  ? afterBeat.commands[c]
                  : null;
              final beforeCommandRef = c < beforeBeat.commands.length
                  ? beforeRefs.commandRefAt(s, b, c)
                  : null;
              final afterCommandRef = c < afterBeat.commands.length
                  ? _refs.commandRefAt(s, b, c)
                  : null;
              if (beforeCommand == null && afterCommand != null) {
                items.add({
                  'kind': 'added',
                  'ref': afterCommandRef,
                  'location': '${afterScene.title} / ${afterBeat.title}',
                  'after': afterCommand.source,
                });
              } else if (beforeCommand != null && afterCommand == null) {
                items.add({
                  'kind': 'removed',
                  'ref': beforeCommandRef,
                  'location': '${beforeScene.title} / ${beforeBeat.title}',
                  'before': beforeCommand.source,
                });
              } else if (beforeCommand != null &&
                  afterCommand != null &&
                  beforeCommand.source != afterCommand.source) {
                items.add({
                  'kind': 'changed',
                  'ref': afterCommandRef,
                  'location': '${afterScene.title} / ${afterBeat.title}',
                  'before': beforeCommand.source,
                  'after': afterCommand.source,
                });
              }
            }
          }
        }
      }
    }
    return items;
  }

  /// 读取已授权附件。只返回附件内容与用户标注，绝不暴露磁盘路径。
  Future<SourceReadResult> sourceRead({
    String? sessionId,
    required String attachmentRef,
  }) async {
    SessionPermission? permission;
    if (sessionId != null) {
      permission = _requireSession(sessionId).permission;
    }
    final attachment = attachments
        .where((item) => item.ref == attachmentRef)
        .firstOrNull;
    if (attachment == null) {
      throw EditorToolError(
        code: EditorToolError.assetMissing,
        message: '附件 $attachmentRef 不存在',
        location: attachmentRef,
        suggestedAction: '让用户重新授权附件',
      );
    }
    if (permission != null && !permission.allowsAttachment(attachmentRef)) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '当前会话没有该附件的读取授权',
        suggestedAction: '让用户在授权面板勾选该附件',
      );
    }
    String? text;
    if (attachment.isText) {
      text = utf8.decode(attachment.bytes, allowMalformed: true);
    }
    return SourceReadResult(
      ref: attachment.ref,
      name: attachment.name,
      mediaType: attachment.mediaType,
      purpose: attachment.purpose,
      sizeBytes: attachment.sizeBytes,
      text: text,
      targetSceneRef: attachment.targetSceneRef,
      targetBeatRef: attachment.targetBeatRef,
      originalSentence: attachment.originalSentence,
      confirmedText: attachment.confirmedText,
      note: attachment.note,
    );
  }

  /// 检索可用素材：本作品、授权附件、授权导入目录与可选官方目录。
  Future<AssetSearchResult> assetSearch({
    String? sessionId,
    String? keyword,
    String? type,
    String? category,
    bool includeMaterials = true,
    int? limit,
    int? cursor,
  }) async {
    final session = sessionId == null ? null : _requireSession(sessionId);
    final query = (keyword ?? '').trim().toLowerCase();
    final tokens = query.isEmpty
        ? const <String>[]
        : {
            for (final part in query.split(RegExp(r'[\s,，、;；/|]+')))
              if (part.isNotEmpty) part,
          }.toList(growable: false);
    final normalizedType = (type ?? '').trim().toLowerCase();
    ({
      int exactMatch,
      int allMatch,
      int hitCount,
      int primaryExact,
      int primaryPrefix,
      int primaryContains,
      int primaryHitCount,
    })?
    scoreCandidate({
      required String key,
      required String name,
      String subtitle = '',
      String searchText = '',
    }) {
      if (tokens.isEmpty) {
        return (
          exactMatch: 0,
          allMatch: 0,
          hitCount: 0,
          primaryExact: 0,
          primaryPrefix: 0,
          primaryContains: 0,
          primaryHitCount: 0,
        );
      }
      final lowerKey = key.toLowerCase();
      final lowerName = name.toLowerCase();
      final primaryText = '$lowerKey $lowerName';
      final fullText = '$primaryText $subtitle $searchText'.toLowerCase();
      var hitCount = 0;
      var primaryHitCount = 0;
      for (final token in tokens) {
        if (fullText.contains(token)) hitCount++;
        if (primaryText.contains(token)) primaryHitCount++;
      }
      // 单词仍要求整词命中；多词只要至少命中 1 个词元即进入候选，再按相关度排序。
      if (hitCount == 0) return null;
      return (
        exactMatch: fullText.contains(query) ? 0 : 1,
        allMatch: hitCount == tokens.length ? 0 : 1,
        hitCount: hitCount,
        primaryExact: (lowerKey == query || lowerName == query) ? 0 : 1,
        primaryPrefix:
            (lowerKey.startsWith(query) || lowerName.startsWith(query)) ? 0 : 1,
        primaryContains: primaryText.contains(query) ? 0 : 1,
        primaryHitCount: primaryHitCount,
      );
    }

    bool kindMatches(String kind) => switch (normalizedType) {
      '' => true,
      'background' || 'cg' || 'character' => kind == 'image',
      'music' || 'sound' => kind == 'audio',
      'image' || 'audio' => kind == normalizedType,
      _ => false,
    };
    final seenKeys = <String>{};
    final items = <AssetCandidate>[];
    final scores =
        <
          ({
            int exactMatch,
            int allMatch,
            int hitCount,
            int primaryExact,
            int primaryPrefix,
            int primaryContains,
            int primaryHitCount,
          })
        >[];
    for (final asset in _project.assets.values) {
      final kind = asset.isImage ? 'image' : 'audio';
      if (!kindMatches(kind)) continue;
      final score = scoreCandidate(key: asset.key, name: asset.name);
      if (score == null) continue;
      if (!seenKeys.add(asset.key)) continue;
      scores.add(score);
      items.add(
        AssetCandidate(
          key: asset.key,
          name: asset.name,
          kind: kind,
          source: 'project',
          status: 'local',
          sizeBytes: asset.bytes.length,
          width: asset.isImage ? asset.width : null,
          height: asset.isImage ? asset.height : null,
          mime: asset.mime,
        ),
      );
    }
    for (final asset in _stagedAssets.values) {
      final kind = asset.isImage ? 'image' : 'audio';
      if (!kindMatches(kind)) continue;
      final score = scoreCandidate(key: asset.key, name: asset.name);
      if (score == null) continue;
      if (!seenKeys.add(asset.key)) continue;
      scores.add(score);
      items.add(
        AssetCandidate(
          key: asset.key,
          name: asset.name,
          kind: kind,
          source: 'staged',
          status: 'cached',
          sizeBytes: asset.bytes.length,
          width: asset.isImage ? asset.width : null,
          height: asset.isImage ? asset.height : null,
          mime: asset.mime,
        ),
      );
    }
    for (final attachment in attachments) {
      if (session != null &&
          !session.permission.allowsAttachment(attachment.ref)) {
        continue;
      }
      final kind = attachment.isImage ? 'image' : 'audio';
      if (!kindMatches(kind)) continue;
      final score = scoreCandidate(key: attachment.ref, name: attachment.name);
      if (score == null) continue;
      if (!seenKeys.add(attachment.ref)) continue;
      scores.add(score);
      items.add(
        AssetCandidate(
          key: attachment.ref,
          name: attachment.name,
          kind: kind,
          source: 'attachment',
          status: 'cached',
          sizeBytes: attachment.sizeBytes,
          mime: attachment.mediaType,
          note: attachment.purpose,
        ),
      );
    }
    final permission = session?.permission;
    if (permission != null) {
      for (final dir in permission.allowedImportDirs) {
        final directory = Directory(dir);
        if (!await directory.exists()) continue;
        try {
          await for (final entity in directory.list(followLinks: false)) {
            if (entity is! File) continue;
            final name = entity.uri.pathSegments.last;
            final extension = name.contains('.')
                ? name.split('.').last.toLowerCase()
                : '';
            final kind = imageFormats.containsKey(extension)
                ? 'image'
                : audioFormats.containsKey(extension)
                ? 'audio'
                : '';
            if (kind.isEmpty) continue;
            if (!kindMatches(kind)) continue;
            final score = scoreCandidate(key: '', name: name);
            if (score == null) continue;
            if (!seenKeys.add(entity.path)) continue;
            final size = await entity.length();
            scores.add(score);
            items.add(
              AssetCandidate(
                key: entity.path,
                name: name,
                kind: kind,
                source: 'importDir',
                status: 'local',
                sizeBytes: size,
                mime: imageFormats[extension] ?? audioFormats[extension] ?? '',
              ),
            );
          }
        } on FileSystemException {
          // 授权目录可能被移动；检索不应因此失败。
        }
      }
    }
    if (includeMaterials && _materialIndex != null && _catalog != null) {
      final index = _materialIndex;
      final catalog = _catalog;
      final categories = switch (normalizedType) {
        '' => const ['background', 'character', 'cg', 'music', 'sound'],
        'image' => const ['background', 'character', 'cg'],
        'audio' => const ['music', 'sound'],
        'background' ||
        'character' ||
        'cg' ||
        'music' ||
        'sound' => [normalizedType],
        _ => const <String>[],
      };
      for (final category in categories) {
        final materialItems = category == 'character'
            ? index.buildCharacterGroups(catalog, const {})
            : index.buildFlatItems(
                switch (category) {
                  'background' => FieldType.background,
                  'cg' => FieldType.cg,
                  'music' => FieldType.music,
                  _ => FieldType.sound,
                },
                catalog,
                const {},
              );
        for (final item in materialItems) {
          final score = scoreCandidate(
            key: item.key,
            name: item.label,
            subtitle: item.subtitle,
            searchText: item.searchText,
          );
          if (score == null) {
            continue;
          }
          if (!seenKeys.add(item.key)) continue;
          scores.add(score);
          final kind = switch (category) {
            'character' => 'character',
            'music' || 'sound' => 'audio',
            _ => 'image',
          };
          final audioUri = catalog.audio(item.key);
          final online = switch (category) {
            'character' => true,
            'music' || 'sound' => audioUri != null,
            'background' =>
              catalog.backgroundPpu.containsKey(item.key.toLowerCase()) ||
                  item.scriptCount > 0,
            'cg' => item.scriptCount > 0,
            _ => false,
          };
          final status =
              item.localAsset != null || _project.assets.containsKey(item.key)
              ? 'local'
              : _stagedAssets.containsKey(item.key)
              ? 'cached'
              : online
              ? 'online'
              : 'unavailable';
          items.add(
            AssetCandidate(
              key: item.key,
              name: item.label,
              kind: kind,
              source: 'official',
              status: status,
              sizeBytes: item.localAsset?.bytes.length,
              mime: item.localAsset?.mime ?? '',
              uri: audioUri?.toString(),
              note: item.subtitle,
              category: item.category,
              semanticLabel: item.semanticLabel,
              summary: item.summary,
              tags: item.tags,
              scriptCount: item.scriptCount > 0 ? item.scriptCount : null,
            ),
          );
        }
      }
    }
    int priority(AssetCandidate item) => switch (item.source) {
      'project' => 0,
      'staged' => 1,
      'attachment' => 2,
      'importDir' => 3,
      'official' => switch (item.status) {
        'local' || 'cached' => 4,
        'online' => 5,
        _ => 6,
      },
      _ => 7,
    };
    final order = List<int>.generate(items.length, (index) => index)
      ..sort((a, b) {
        if (tokens.isNotEmpty) {
          final sa = scores[a];
          final sb = scores[b];
          final byExact = sa.exactMatch.compareTo(sb.exactMatch);
          if (byExact != 0) return byExact;
          final byAll = sa.allMatch.compareTo(sb.allMatch);
          if (byAll != 0) return byAll;
          final byHits = sb.hitCount.compareTo(sa.hitCount);
          if (byHits != 0) return byHits;
          final byPrimaryExact = sa.primaryExact.compareTo(sb.primaryExact);
          if (byPrimaryExact != 0) return byPrimaryExact;
          final byPrimaryPrefix = sa.primaryPrefix.compareTo(sb.primaryPrefix);
          if (byPrimaryPrefix != 0) return byPrimaryPrefix;
          final byPrimaryContains = sa.primaryContains.compareTo(
            sb.primaryContains,
          );
          if (byPrimaryContains != 0) return byPrimaryContains;
          final byPrimaryHits = sb.primaryHitCount.compareTo(
            sa.primaryHitCount,
          );
          if (byPrimaryHits != 0) return byPrimaryHits;
        }
        final byPriority = priority(items[a]).compareTo(priority(items[b]));
        return byPriority != 0 ? byPriority : a.compareTo(b);
      });
    final all = [for (final index in order) items[index]];
    final categoryCounts = <String, int>{};
    for (final item in all) {
      if (item.category.isEmpty) continue;
      categoryCounts[item.category] = (categoryCounts[item.category] ?? 0) + 1;
    }
    final sortedCategories = categoryCounts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });
    final categories = Map<String, int>.unmodifiable(
      Map.fromEntries(sortedCategories),
    );
    final normalizedCategory = (category ?? '').trim().toLowerCase();
    var filtered = all;
    if (normalizedCategory.isNotEmpty) {
      final exact = all
          .where((item) => item.category.toLowerCase() == normalizedCategory)
          .toList();
      filtered = exact.isNotEmpty
          ? exact
          : all
                .where(
                  (item) =>
                      item.category.toLowerCase().contains(normalizedCategory),
                )
                .toList();
    }
    final offset = (cursor ?? 0).clamp(0, 1 << 30);
    final effectiveLimit = (limit ?? 20).clamp(1, 50);
    final end = min(offset + effectiveLimit, filtered.length);
    final page = offset >= filtered.length
        ? const <AssetCandidate>[]
        : filtered.sublist(offset, end);
    final note = filtered.isEmpty && !includeMaterials
        ? '当前未检索官方素材目录（includeMaterials=false），作品本地素材库暂无匹配素材；如需使用官方背景、立绘、CG、BGM 或音效，请传 includeMaterials=true（官方 online 资源可直接引用播放）。'
        : filtered.isEmpty && normalizedCategory.isNotEmpty && all.isNotEmpty
        ? '分类「${category!.trim()}」下暂无匹配素材，可用分类分布见 categories 字段。'
        : filtered.isEmpty && query.isNotEmpty
        ? '未命中关键词「${keyword!.trim()}」，可改用上位场景词或地点名重试，或不传 keyword 分页浏览。'
        : 'status=online 表示官方目录可用资源，可直接写入脚本并由播放器在线加载，无需额外授权或导入；仅 status=unavailable 不可写入。';
    return AssetSearchResult(
      items: page,
      totalCount: filtered.length,
      nextCursor: end < filtered.length ? end : null,
      note: note,
      categories: categories,
    );
  }

  /// 预览单个素材的详情与可用差分键；未精确命中时返回候选列表。
  Future<Map<String, Object?>> assetPreview({
    String? sessionId,
    String? assetKey,
    String? keyword,
    bool includeMaterials = true,
  }) async {
    final catalog = _catalog;
    final trimmedKey = assetKey?.trim();
    final requestedKey = (trimmedKey == null || trimmedKey.isEmpty)
        ? null
        : trimmedKey;
    final trimmedKeyword = keyword?.trim();
    final normalizedKeyword = (trimmedKeyword == null || trimmedKeyword.isEmpty)
        ? null
        : trimmedKeyword;
    final baseKey = requestedKey == null
        ? null
        : catalog?.characterBase(requestedKey);
    final search = await assetSearch(
      sessionId: sessionId,
      keyword: baseKey ?? requestedKey ?? normalizedKeyword,
      includeMaterials: includeMaterials,
      limit: requestedKey == null ? null : 50,
    );
    AssetCandidate? hit;
    EditorMaterialItem? matchedGroup;
    if (requestedKey != null) {
      final lower = requestedKey.toLowerCase();
      for (final item in search.items) {
        if (item.key == requestedKey || item.key.toLowerCase() == lower) {
          hit = item;
          break;
        }
      }
      if (hit == null && baseKey != null) {
        for (final item in search.items) {
          if (item.key.toLowerCase() == baseKey) {
            hit = item;
            break;
          }
        }
      }
      final index = _materialIndex;
      if (hit == null &&
          catalog != null &&
          catalog.characters.isNotEmpty &&
          index != null) {
        matchedGroup = index
            .buildCharacterGroups(catalog, _project.assets)
            .where((item) => item.containsKey(requestedKey))
            .firstOrNull;
        if (matchedGroup != null) {
          hit = search.items
              .where((item) => item.key == matchedGroup!.key)
              .firstOrNull;
        }
      }
      hit ??= search.items
          .where((item) => item.name.toLowerCase() == lower)
          .firstOrNull;
    }

    final resolvedFromRequest =
        requestedKey != null && catalog != null && catalog.characters.isNotEmpty
        ? resolveCharacterVariants(catalog, requestedKey, index: _materialIndex)
        : null;

    if (hit == null && resolvedFromRequest == null) {
      return {
        'items': [for (final item in search.items.take(5)) item.toJson()],
        'note': search.note,
      };
    }

    final preview = hit != null
        ? <String, Object?>{...hit.toJson()}
        : <String, Object?>{
            'key': baseKey ?? requestedKey!,
            'name': requestedKey!,
            'kind': 'character',
            'source': 'official',
            'status': 'online',
          };
    if ((hit?.kind == 'character' || resolvedFromRequest != null) &&
        catalog != null &&
        catalog.characters.isNotEmpty) {
      final lookupKey = resolvedFromRequest != null ? requestedKey! : hit!.key;
      final index = _materialIndex;
      if (index != null) {
        matchedGroup ??= index
            .buildCharacterGroups(catalog, _project.assets)
            .where((item) => item.containsKey(lookupKey))
            .firstOrNull;
        final appearances = matchedGroup?.appearances ?? const [];
        if (appearances.isNotEmpty) {
          preview['appearances'] = [
            for (final appearance in appearances)
              {
                'key': appearance.key,
                'label': appearance.label,
                'variantCount': appearance.variants.length,
              },
          ];
        }
      }
      final resolved =
          resolvedFromRequest ??
          resolveCharacterVariants(catalog, lookupKey, index: _materialIndex);
      if (resolved != null) {
        preview['variants'] = [
          for (final variant in resolved.variants.take(24))
            {
              'key': variant.key,
              'label': variant.label,
              'subtitle': variant.subtitle,
              if (variant.expressionLabel.isNotEmpty)
                'expression': variant.expressionLabel,
            },
        ];
        preview['variantCount'] = resolved.variants.length;
      }
      preview['usageHint'] =
          'charslot.name 请直接使用 key 或 variants[*].key，不要填写中文显示名';
    }
    final localKey = hit?.key ?? requestedKey;
    final localAsset = localKey == null
        ? null
        : (_project.assets[localKey] ?? _stagedAssets[localKey]);
    if (localAsset != null && audioFormats.containsKey(localAsset.extension)) {
      try {
        final features = await _audioFeatureExtractor.analyzeBytes(
          localAsset.bytes,
          formatHint: localAsset.extension.isEmpty
              ? null
              : localAsset.extension,
        );
        preview['audioFeatures'] = features.toJson();
      } catch (error) {
        // 音频特征提取失败时优雅降级，保留基础元数据避免中断预览。
        preview['audioFeatures'] = AudioAcousticFeatures.unavailable(
          '音频特征提取失败：$error',
        ).toJson();
      }
    }
    return preview;
  }

  /// 导入素材到会话暂存区。只有引用它的编辑批次提交时才会随作品落盘。
  Future<AssetImportResult> assetImport({
    required String sessionId,
    required String leaseToken,
    String? attachmentRef,
    String? directoryPath,
    Uint8List? bytes,
    String? name,
  }) async {
    final session = _requireWriter(sessionId, leaseToken);
    Uint8List? payload;
    String? sourceName;
    if (attachmentRef != null) {
      if (!session.permission.allowsAttachment(attachmentRef)) {
        throw const EditorToolError(
          code: EditorToolError.permissionDenied,
          message: '当前会话没有该附件的导入授权',
          suggestedAction: '让用户勾选附件后再导入',
        );
      }
      final attachment = attachments
          .where((item) => item.ref == attachmentRef)
          .firstOrNull;
      if (attachment == null) {
        throw EditorToolError(
          code: EditorToolError.assetMissing,
          message: '附件 $attachmentRef 不存在',
          location: attachmentRef,
        );
      }
      payload = attachment.bytes;
      sourceName = attachment.name;
    } else if (directoryPath != null) {
      if (!session.permission.allowsImportPath(directoryPath)) {
        throw const EditorToolError(
          code: EditorToolError.permissionDenied,
          message: '路径不在授权导入目录内',
          suggestedAction: '让用户授权该目录，或把文件复制到已授权目录',
        );
      }
      final file = File(directoryPath);
      if (!await file.exists()) {
        throw EditorToolError(
          code: EditorToolError.assetMissing,
          message: '导入文件不存在',
          location: directoryPath,
        );
      }
      payload = await file.readAsBytes();
      sourceName = file.uri.pathSegments.last;
    } else if (bytes != null) {
      payload = bytes;
      sourceName = name;
    } else {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: 'assetImport 需要附件引用、授权目录文件或生成图字节之一',
      );
    }
    final info = EditorMediaProbe.inspect(payload);
    if (info == null) {
      throw const EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: '文件魔数不是支持的图片或音频格式',
        suggestedAction: '仅支持 PNG/JPEG/WebP/MP3/WAV/M4A/OGG',
      );
    }
    if (payload.length > maxAssetBytes) {
      throw EditorToolError(
        code: EditorToolError.quotaExceeded,
        message: '单个素材超过 32 MiB',
        details: {'sizeBytes': payload.length, 'limit': maxAssetBytes},
      );
    }
    if (info.isImage && (info.width > 8192 || info.height > 8192)) {
      throw EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: '图片宽高超过 8192 像素',
        details: {'width': info.width, 'height': info.height},
      );
    }
    var resolvedName = (name ?? sourceName ?? 'generated').trim();
    if (resolvedName.isEmpty) resolvedName = 'generated';
    final lower = resolvedName.toLowerCase();
    if (!lower.endsWith('.${info.extension}')) {
      resolvedName =
          '${resolvedName.replaceAll(RegExp(r'\.[A-Za-z0-9]+$'), '')}.${info.extension}';
    }
    final EditorAsset asset;
    try {
      asset = EditorAsset.create(
        resolvedName,
        payload,
        width: info.width,
        height: info.height,
      );
    } on FormatException catch (error) {
      throw EditorToolError(
        code: EditorToolError.unsupportedAsset,
        message: error.message,
      );
    }
    if (_project.assets.containsKey(asset.key) ||
        _stagedAssets.containsKey(asset.key)) {
      return AssetImportResult(
        assetKey: asset.key,
        name: asset.name,
        extension: asset.extension,
        sizeBytes: asset.bytes.length,
        reused: true,
        width: asset.width,
        height: asset.height,
      );
    }
    final existingBytes = _project.assetBytes;
    final stagedBytes = _project.additionalAssetBytes(_stagedAssets);
    final limit = _assetLimit;
    if (existingBytes + stagedBytes + asset.bytes.length > limit) {
      throw EditorToolError(
        code: EditorToolError.quotaExceeded,
        message: assetLimitMessage(limit),
        details: {
          'existingBytes': existingBytes,
          'stagedBytes': stagedBytes,
          'incomingBytes': asset.bytes.length,
          'limit': limit,
        },
        suggestedAction: '删除不用的素材或压缩图片后再导入',
      );
    }
    _stagedAssets[asset.key] = asset;
    await sessionStore.writeTemp(
      projectId,
      'staged_${asset.key}.json',
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'name': asset.name,
            'width': asset.width,
            'height': asset.height,
            'data': base64Encode(asset.bytes),
          }),
        ),
      ),
    );
    await _persist();
    return AssetImportResult(
      assetKey: asset.key,
      name: asset.name,
      extension: asset.extension,
      sizeBytes: asset.bytes.length,
      reused: false,
      width: asset.width,
      height: asset.height,
    );
  }

  Future<StoryValidateResult> storyValidate({String? sessionId}) async {
    if (sessionId != null) _requireSession(sessionId);
    final issues = <Map<String, Object?>>[];
    for (final issue in _project.validateIssues()) {
      issues.add({
        'message': issue.message,
        'sceneRef': issue.sceneIndex >= 0
            ? _refs.sceneRefAt(issue.sceneIndex)
            : null,
        'beatRef': issue.sceneIndex >= 0 && issue.beatIndex >= 0
            ? _refs.beatRefAt(issue.sceneIndex, issue.beatIndex)
            : null,
        'commandRef':
            issue.sceneIndex >= 0 &&
                issue.beatIndex >= 0 &&
                issue.commandIndex >= 0
            ? _refs.commandRefAt(
                issue.sceneIndex,
                issue.beatIndex,
                issue.commandIndex,
              )
            : null,
        'severity': 'error',
      });
    }
    final missingAssets = <Map<String, Object?>>[];
    for (final (s, scene) in _project.scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        for (final (c, command) in beat.commands.indexed) {
          final raw = command.parsedRaw;
          final tag = raw?.tag ?? command.tag;
          final args = raw?.args ?? command.args;
          for (final field in editorFields[tag]?.$2 ?? const <EditorField>[]) {
            if (!field.isAsset) continue;
            final value = (args[field.key] ?? '').trim();
            if (!value.startsWith('local_')) continue;
            if (_project.assets.containsKey(value)) continue;
            missingAssets.add({
              'assetKey': value,
              'arg': field.key,
              'tag': tag,
              'sceneRef': _refs.sceneRefAt(s),
              'beatRef': _refs.beatRefAt(s, b),
              'commandRef': _refs.commandRefAt(s, b, c),
              'message': '引用的本地素材不存在',
            });
          }
          final catalog = _catalog;
          if (catalog != null) {
            bool skipKey(String value) =>
                value.isEmpty ||
                value == 'char_empty' ||
                value.startsWith('local_');
            void addOfficialMissing(String value, String arg, String message) {
              missingAssets.add({
                'assetKey': value,
                'arg': arg,
                'tag': tag,
                'sceneRef': _refs.sceneRefAt(s),
                'beatRef': _refs.beatRefAt(s, b),
                'commandRef': _refs.commandRefAt(s, b, c),
                'message': message,
              });
            }

            switch (tag) {
              case 'charslot' || 'character' || 'charactercutin':
                if (catalog.characters.isNotEmpty) {
                  final checks = [
                    ('name', args['name'] ?? ''),
                    if (tag == 'character') ('name2', args['name2'] ?? ''),
                  ];
                  for (final (arg, raw) in checks) {
                    final value = raw.trim();
                    if (skipKey(value)) continue;
                    if (catalog.character(value) == null) {
                      addOfficialMissing(
                        value,
                        arg,
                        '立绘键不在官方目录中，请填写官方立绘键（如 char_002_amiya_1），不要填写中文显示名',
                      );
                    }
                  }
                }
              case 'background':
                if (catalog.backgroundPpu.isNotEmpty) {
                  final value = (args['image'] ?? '').trim();
                  if (!skipKey(value)) {
                    final lower = value.toLowerCase();
                    final known =
                        catalog.backgroundPpu.containsKey(lower) ||
                        (_materialIndex?.data.backgrounds.containsKey(lower) ??
                            false);
                    if (!known) {
                      addOfficialMissing(
                        value,
                        'image',
                        '背景键不在官方目录中，请填写官方背景键（如 bg_corridor）',
                      );
                    }
                  }
                }
              case 'playmusic' || 'playsound':
                if (catalog.variables.isNotEmpty) {
                  for (final arg in const ['key', 'intro']) {
                    final value = (args[arg] ?? '').trim();
                    if (skipKey(value)) continue;
                    if (catalog.audio(value) == null) {
                      addOfficialMissing(
                        value,
                        arg,
                        '音频键不在官方目录中，请填写官方音频键（如 \$bgm1）',
                      );
                    }
                  }
                }
            }
          }
        }
      }
    }
    final branches = _branchAnalysis();
    final structureBytes = utf8
        .encode(jsonEncode(_project.toJson(inlineAssets: false)))
        .length;
    final stagedBytes = _project.additionalAssetBytes(_stagedAssets);
    final assetBytes = _project.assetBytes + stagedBytes;
    final portableBytes = _project.portableSize();
    final limit = _assetLimit;
    final oversized = [
      for (final asset in [..._project.assets.values, ..._stagedAssets.values])
        if (asset.bytes.length > maxAssetBytes) asset.name,
      for (final asset in _project.prtsAssets.values)
        if ((asset.bytes?.length ?? 0) > maxAssetBytes) asset.sourceKey,
    ];
    final sizes = <String, Object?>{
      'structureBytes': structureBytes,
      'assetBytes': assetBytes,
      'stagedBytes': stagedBytes,
      'portableBytes': portableBytes,
      'projectLimit': limit,
      'assetLimit': maxAssetBytes,
      'withinProjectLimit': assetBytes <= limit,
      'withinAssetLimit': oversized.isEmpty,
      'note': 'assetBytes 含已内嵌和暂存素材，按原始字节计算。portableBytes 为不打包 PRTS 的导出大小。',
    };
    if (assetBytes > limit) {
      issues.add({'message': assetLimitMessage(limit), 'severity': 'error'});
    }
    if (oversized.isNotEmpty) {
      issues.add({
        'message': '单项素材超过 32 MiB：${oversized.join('、')}',
        'severity': 'error',
      });
    }
    if (structureBytes > maxDraftMetadataBytes ||
        portableBytes > portableFileLimit(limit)) {
      issues.add({'message': '作品文件过大，请精简剧本或减少素材', 'severity': 'error'});
    }
    return StoryValidateResult(
      ok: issues.isEmpty && missingAssets.isEmpty,
      revision: _revision,
      issues: issues,
      missingAssets: missingAssets,
      branches: branches,
      sizes: sizes,
    );
  }

  /// 冻结当前工作副本并另存为独立作品。原作品不受影响。
  Future<EditorProject> saveAsNewProject({
    required String sessionId,
    required String leaseToken,
    String? title,
  }) async {
    final session = _requireWriter(sessionId, leaseToken);
    if (!session.scope.wholeProject) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '限定范围会话不能另存整份作品',
        suggestedAction: '把会话授权范围设为全作品后再另存',
      );
    }
    final repo = repository;
    if (repo == null) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '当前工作区没有连接作品存储，无法另存',
      );
    }
    final newTitle = (title ?? '').trim();
    final frozen = _project.copyWith(
      id: newProjectId(),
      title: newTitle.isEmpty ? _project.title : newTitle,
      updatedAt: DateTime.now(),
      derivedFrom: _project.derivedFrom ?? projectId,
      clearDeletedAt: true,
    );
    await repo.save(frozen);
    final readBack = await repo.load(frozen.id);
    if (readBack == null || _fingerprint(readBack) != _fingerprint(frozen)) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '另存后回读校验失败',
        retryable: true,
      );
    }
    return readBack;
  }

  /// 合并回原作品。原作品被外部修改或软删除时拒绝覆盖，并保留可回退快照。
  Future<MergeResult> mergeBackToOriginal({
    required String sessionId,
    required String leaseToken,
  }) async {
    final session = _requireWriter(sessionId, leaseToken);
    if (!session.scope.wholeProject) {
      throw const EditorToolError(
        code: EditorToolError.permissionDenied,
        message: '限定范围会话不能合并整份作品',
      );
    }
    final repo = repository;
    if (repo == null) {
      throw const EditorToolError(
        code: EditorToolError.invalidOperation,
        message: '当前工作区没有连接作品存储，无法合并',
      );
    }
    final original = await repo.load(projectId);
    if (original == null || original.deletedAt != null) {
      throw const EditorToolError(
        code: EditorToolError.originalDeleted,
        message: '原作品已被删除或移入最近删除，不能写回',
        suggestedAction: '让用户恢复原作品，或改用 saveAsNewProject 另存',
      );
    }
    if (_fingerprint(original) != _baseFingerprint) {
      throw EditorToolError(
        code: EditorToolError.originalModified,
        message: '原作品在本次编辑期间被外部修改，已阻止静默覆盖',
        retryable: false,
        details: {
          'expectedFingerprint': _baseFingerprint,
          'currentFingerprint': _fingerprint(original),
          'baseUpdatedAt': _baseUpdatedAt?.toIso8601String(),
          'currentUpdatedAt': original.updatedAt.toIso8601String(),
        },
        suggestedAction: '让用户选择另存为新作品，或重新打开工作副本后再合并',
      );
    }
    final snapshotName =
        'rollback_${DateTime.now().microsecondsSinceEpoch}.json';
    await sessionStore.writeTemp(
      projectId,
      snapshotName,
      Uint8List.fromList(
        utf8.encode(jsonEncode(original.toJson(inlineAssets: true))),
      ),
    );
    final merged = EditorProject(
      id: original.id,
      title: original.title,
      scenes: _project.scenes,
      assets: _project.assets,
      prtsAssets: _project.prtsAssets,
      updatedAt: DateTime.now(),
      derivedFrom: original.derivedFrom,
      lastPosition: _project.lastPosition ?? original.lastPosition,
      recentMaterials: _project.recentMaterials,
    );
    await repo.save(merged);
    final readBack = await repo.load(projectId);
    if (readBack == null || _fingerprint(readBack) != _fingerprint(merged)) {
      throw const EditorToolError(
        code: EditorToolError.originalModified,
        message: '写回后回读校验失败，原作品可能被并发修改',
        retryable: true,
        suggestedAction: '重新读取原作品后再试；回退快照已保留在会话暂存区',
      );
    }
    _project = readBack;
    _baseFingerprint = _fingerprint(readBack);
    _baseUpdatedAt = readBack.updatedAt;
    _dirty = false;
    _revision += 1;
    _snapshots[_revision] = (project: _project, refs: _refs.clone());
    await _persist();
    return MergeResult(
      project: readBack,
      revision: _revision,
      snapshotName: snapshotName,
    );
  }

  /// 将编辑器外部（手动编辑/撤销/重做）产生的最新作品同步进工作区，
  /// 推进版本号并刷新引用表，避免内置助手把用户手改误判为外部篡改冲突。
  int syncExternalProject(
    EditorProject next, {
    bool bumpRevision = true,
    bool invalidateSnapshots = false,
  }) {
    _project = next;
    _baseFingerprint = _fingerprint(next);
    _baseUpdatedAt = next.updatedAt;
    if (!_refs.matches(next)) {
      _refs = EditorRefTable.fromProject(next);
    }
    if (bumpRevision) {
      _revision += 1;
      _snapshots[_revision] = (project: _project, refs: _refs.clone());
    }
    if (invalidateSnapshots) {
      _snapshots
        ..clear()
        ..[_revision] = (project: _project, refs: _refs.clone());
    }
    return _revision;
  }

  static const _maxRollbackSnapshots = 5;

  /// 把当前工作副本保存为可回退快照，仅保留最近 5 份。
  Future<String> saveRollbackSnapshot({String label = 'auto'}) async {
    final name = 'rollback_${DateTime.now().microsecondsSinceEpoch}.json';
    final payload = <String, Object?>{
      ..._project.toJson(inlineAssets: true),
      'rollbackLabel': label,
    };
    await sessionStore.writeTemp(
      projectId,
      name,
      Uint8List.fromList(utf8.encode(jsonEncode(payload))),
    );
    final snapshots = await listRollbackSnapshots();
    for (var i = _maxRollbackSnapshots; i < snapshots.length; i++) {
      await sessionStore.removeTemp(projectId, snapshots[i]);
    }
    return name;
  }

  /// 列出按时间倒序排列的回滚快照文件名。
  Future<List<String>> listRollbackSnapshots() async {
    final names = [
      for (final name in await sessionStore.listTemp(projectId))
        if (name.startsWith('rollback_') && name.endsWith('.json')) name,
    ];
    names.sort((a, b) => b.compareTo(a));
    return names;
  }

  /// 读取回滚快照；非法文件名（路径穿越）或损坏内容返回 null。
  Future<EditorProject?> loadRollbackSnapshot(String name) async {
    if (!name.startsWith('rollback_') ||
        name.contains('/') ||
        name.contains(r'\') ||
        name.contains('..')) {
      return null;
    }
    final bytes = await sessionStore.readTemp(projectId, name);
    if (bytes == null) return null;
    try {
      return EditorProject.decode(bytes, assetLimit: maxStoredAssetBytes);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// 更新当前激活对话并落盘。
  Future<void> setActiveConversationId(String? conversationId) async {
    _activeConversationId = conversationId;
    await _persist();
  }

  /// 插入或更新对话索引摘要；超出 [maxConversations] 时淘汰最旧的非激活对话。
  ///
  /// 返回被淘汰并已删除明细文件的对话 id 列表。
  Future<List<String>> upsertConversationSummary(
    AgentConversationSummary summary, {
    bool setActive = false,
    int maxConversations = maxConversationsPerProject,
  }) async {
    if (setActive) _activeConversationId = summary.id;
    final existingIndex = _conversations.indexWhere(
      (item) => item.id == summary.id,
    );
    if (existingIndex >= 0 &&
        _conversations[existingIndex].updatedAt == summary.updatedAt) {
      // 时间戳未变化时（如重命名或封存）原地替换，避免同时间戳条目发生相对位置抖动。
      _conversations[existingIndex] = summary;
    } else {
      if (existingIndex >= 0) _conversations.removeAt(existingIndex);
      var index = _conversations.indexWhere(
        (item) => item.updatedAt.isBefore(summary.updatedAt),
      );
      if (index == -1) index = _conversations.length;
      _conversations.insert(index, summary);
    }

    final evicted = <String>[];
    final limit = maxConversations < 0 ? 0 : maxConversations;
    while (_conversations.length > limit) {
      final target = _conversations.lastIndexWhere(
        (item) => item.id != _activeConversationId,
      );
      if (target == -1) break;
      final removed = _conversations.removeAt(target);
      evicted.add(removed.id);
    }
    for (final id in evicted) {
      await sessionStore.deleteConversation(projectId, id);
    }
    await _persist();
    return evicted;
  }

  /// 移除指定对话索引摘要；可选同步切换激活对话。
  Future<bool> removeConversationSummary(
    String conversationId, {
    String? nextActiveConversationId,
    bool updateActive = false,
  }) async {
    final before = _conversations.length;
    _conversations.removeWhere((item) => item.id == conversationId);
    final removed = _conversations.length != before;
    if (updateActive) _activeConversationId = nextActiveConversationId;
    await _persist();
    return removed;
  }

  /// 清空作品下的全部对话索引并落盘。
  Future<void> clearConversationSummaries() async {
    _conversations.clear();
    _activeConversationId = null;
    await _persist();
  }

  Future<void> addOriginalSentence(OriginalSentenceEntry entry) async {
    originalSentences.add(entry);
    await _persist();
  }

  Future<void> addPendingCandidate(PendingCandidate candidate) async {
    pendingCandidates.add(candidate);
    await _persist();
  }

  Future<bool> removePendingCandidate(String id) async {
    final before = pendingCandidates.length;
    pendingCandidates.removeWhere((item) => item.id == id);
    if (pendingCandidates.length == before) return false;
    await _persist();
    return true;
  }

  Future<void> recordUnknownBilling(UnknownBillingRecord record) async {
    unknownBilling.add(record);
    await _persist();
  }

  Future<void> _persist() async {
    final meta = WorkingCopyMeta(
      copyId: '${projectId}_working',
      sourceProjectId: projectId,
      title: _project.title,
      revision: _revision,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
      baseFingerprint: _baseFingerprint,
      baseUpdatedAt: _baseUpdatedAt,
      dirty: _dirty,
      ownerKind: currentWriter?.ownerKind.name ?? '',
      ownerSessionId: _writerSessionId ?? '',
      stagedAssetKeys: _stagedAssets.keys.toList()..sort(),
      pendingAttachmentKeys: [for (final item in attachments) item.ref]..sort(),
    );
    await sessionStore.write(
      projectId,
      AgentProjectSessionData(
        projectId: projectId,
        activeConversationId: _activeConversationId,
        conversations: List.of(_conversations),
        originalSentences: originalSentences,
        requestRecords: requestRecords,
        unknownBilling: unknownBilling,
        pendingCandidates: pendingCandidates,
        workingCopy: meta,
        refTable: _refs.toJson(),
        activeContext: activeContext?.toJson(),
        workingProjectJson: null,
      ),
    );
  }

  Future<void> _removeStagedFile(String key) =>
      sessionStore.removeTemp(projectId, 'staged_$key.json');

  Map<String, EditorAsset> _availableAssets() => {
    ..._project.assets,
    ..._stagedAssets,
    for (final asset in _validAttachmentAssets().values) asset.key: asset,
  };

  Map<String, EditorAsset> _validAttachmentAssets() {
    final result = <String, EditorAsset>{};
    for (final attachment in attachments) {
      final info = EditorMediaProbe.inspect(attachment.bytes);
      if (info == null) continue;
      if (attachment.bytes.length > maxAssetBytes) continue;
      if (info.isImage && (info.width > 8192 || info.height > 8192)) continue;
      try {
        final name = attachment.name.contains('.')
            ? attachment.name
            : '${attachment.name}.${info.extension}';
        result[attachment.ref] = EditorAsset.create(
          name,
          attachment.bytes,
          width: info.width,
          height: info.height,
        );
      } on FormatException {
        // 无效附件留给 patch 报 ASSET_MISSING。
      }
    }
    return result;
  }

  /// 生成受控的素材候选：附件按 ref 解析成素材键，patch 据此复用同一字节。
  Map<String, String> get attachmentAssetKeys => {
    for (final entry in _validAttachmentAssets().entries)
      entry.key: entry.value.key,
  };

  Map<String, Object?>? _outcomeRecord(PatchOutcome outcome) => {
    'applied': outcome.applied,
    'dryRun': outcome.dryRun,
    'revision': outcome.revision,
    'tempRefs': outcome.tempRefs,
    'warnings': outcome.warnings,
    'changes': outcome.changes,
    'affectedRefs': outcome.affectedRefs,
    'affectedScenes': outcome.affectedScenes,
    'removedRefs': outcome.removedRefs,
    'diff': outcome.diff,
  };

  PatchOutcome _replayOutcome(RequestRecord record) {
    final raw = record.result;
    final data = raw is Map ? Map<String, Object?>.from(raw) : const {};
    return PatchOutcome(
      applied: data['applied'] == true,
      dryRun: false,
      replayed: true,
      revision: record.revision ?? _revision,
      project: _project,
      refs: _refs,
      tempRefs: _stringMap(data['tempRefs']),
      attachedAssets: const {},
      warnings: _stringList(data['warnings']),
      changes: _mapList(data['changes']),
      affectedRefs: _stringList(data['affectedRefs']),
      affectedScenes: _stringList(data['affectedScenes']),
      removedRefs: _stringList(data['removedRefs']),
      diff: data['diff'] is Map
          ? Map<String, Object?>.from(data['diff'] as Map)
          : const {},
    );
  }

  String _requestHash(
    String sessionId,
    int baseRevision,
    bool dryRun,
    List<Map<String, Object?>> operations,
  ) {
    final payload = jsonEncode({
      'session': sessionId,
      'revision': baseRevision,
      'dryRun': dryRun,
      'operations': operations,
    });
    return sha256.convert(utf8.encode(payload)).toString();
  }

  String _newSessionId() {
    final bytes = List<int>.generate(8, (_) => _random.nextInt(256));
    return 'sess_${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
  }

  String _newLease() {
    final bytes = List<int>.generate(16, (_) => _random.nextInt(256));
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// patch 已按引用校验范围；这里再确认结果没有触碰范围外场景。
  void _checkScopeResult(EditorScope scope, EditorPatchResult result) {
    if (scope.wholeProject) return;
    for (final sceneRef in result.affectedScenes) {
      if (!result.refs.sceneRefs.contains(sceneRef)) continue;
      if (!scope.allows(result.refs, sceneRef)) {
        throw EditorToolError(
          code: EditorToolError.permissionDenied,
          message: '批次结果超出会话授权范围',
          location: sceneRef,
          suggestedAction: '请求用户扩大授权范围，或在授权范围内拆分操作',
        );
      }
    }
  }

  List<Map<String, Object?>> _branchAnalysis() {
    final labels = <String>{};
    final jumps = <String>{};
    final rows = <Map<String, Object?>>[];
    for (final scene in _project.scenes) {
      for (final beat in scene.beats) {
        for (final command in beat.commands) {
          if (command.tag == 'label' &&
              command.args['name']!.trim().isNotEmpty) {
            labels.add(command.args['name']!.trim());
          }
          for (final tag in const ['warp', 'predicate', 'decision']) {
            if (command.tag != tag) continue;
            for (final key in const ['name', 'target', 'label', 'goto']) {
              final value = command.args[key]?.trim() ?? '';
              if (value.isNotEmpty && !value.startsWith(r'$')) {
                jumps.add(value);
              }
            }
          }
        }
      }
    }
    for (final target in jumps) {
      if (!labels.contains(target)) {
        rows.add({
          'kind': 'missingLabel',
          'target': target,
          'message': '跳转目标 $target 没有对应的 label 指令',
        });
      }
    }
    for (final (s, scene) in _project.scenes.indexed) {
      var jumped = false;
      for (final (b, beat) in scene.beats.indexed) {
        final hasLabel = beat.commands.any(
          (command) =>
              command.tag == 'label' && command.args['name']!.trim().isNotEmpty,
        );
        final hasConditional = beat.commands.any(
          (command) => command.tag == 'predicate' || command.tag == 'decision',
        );
        final hasWarp = beat.commands.any((command) => command.tag == 'warp');
        if (hasLabel || hasConditional || hasWarp) jumped = false;
        if (jumped) {
          rows.add({
            'kind': 'unreachable',
            'sceneRef': _refs.sceneRefAt(s),
            'beatRef': _refs.beatRefAt(s, b),
            'message': '前面的无条件 warp 可能跳过该分镜',
          });
        }
        if (hasWarp && !hasConditional) jumped = true;
      }
    }
    return rows;
  }

  /// 跨镜继承：当前分镜没有重新设置背景/音乐时，记录来源分镜。
  List<Map<String, Object?>> _inheritanceRows() {
    final rows = <Map<String, Object?>>[];
    String? background;
    String? backgroundFrom;
    String? music;
    String? musicFrom;
    for (final (s, scene) in _project.scenes.indexed) {
      for (final (b, beat) in scene.beats.indexed) {
        for (final command in beat.commands) {
          final args = command.args;
          switch (command.tag) {
            case 'background' || 'backgroundtween':
              background = args['image'] ?? args['name'] ?? '';
              backgroundFrom = _refs.beatRefAt(s, b);
            case 'stopmusic':
              music = null;
              musicFrom = null;
            case 'playmusic':
              music = args['key'] ?? '';
              musicFrom = _refs.beatRefAt(s, b);
          }
        }
        final inherited = <String, Object?>{};
        final hasBackground = beat.commands.any(
          (command) =>
              command.tag == 'background' || command.tag == 'backgroundtween',
        );
        if (!hasBackground && background != null && background.isNotEmpty) {
          inherited['background'] = {
            'value': background,
            'fromBeatRef': backgroundFrom,
          };
        }
        final hasMusic = beat.commands.any(
          (command) => command.tag == 'playmusic' || command.tag == 'stopmusic',
        );
        if (!hasMusic && music != null && music.isNotEmpty) {
          inherited['music'] = {'value': music, 'fromBeatRef': musicFrom};
        }
        if (inherited.isNotEmpty) {
          rows.add({
            'sceneRef': _refs.sceneRefAt(s),
            'beatRef': _refs.beatRefAt(s, b),
            'inherited': inherited,
          });
        }
      }
    }
    return rows;
  }

  Map<String, Object?> _inheritedFor(int sceneIndex, int beatIndex) {
    final rows = _inheritanceRows();
    for (final row in rows) {
      if (row['sceneRef'] == _refs.sceneRefAt(sceneIndex) &&
          row['beatRef'] == _refs.beatRefAt(sceneIndex, beatIndex)) {
        return Map<String, Object?>.from(row['inherited']! as Map);
      }
    }
    return const {};
  }
}

(List<T>, int?) _page<T>(List<T> items, int offset, int size) {
  final page = items.skip(offset).take(size).toList();
  final next = offset + page.length;
  return (page, next < items.length ? next : null);
}

String _fingerprint(EditorProject project) => sha256
    .convert(utf8.encode(jsonEncode(project.toJson(inlineAssets: false))))
    .toString();

Uint8List bytesOf(List<int> bytes) => Uint8List.fromList(bytes);

List<String> _stringList(Object? raw) => [
  for (final item in raw as List? ?? const [])
    if (item is String) item,
];

Map<String, String> _stringMap(Object? raw) {
  if (raw is! Map) return const {};
  return {
    for (final entry in raw.entries)
      if (entry.value is String) entry.key.toString(): entry.value as String,
  };
}

List<Map<String, Object?>> _mapList(Object? raw) => [
  for (final item in raw as List? ?? const [])
    if (item is Map) Map<String, Object?>.from(item),
];

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}

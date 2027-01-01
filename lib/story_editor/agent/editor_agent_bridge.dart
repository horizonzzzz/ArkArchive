import 'dart:async';
import 'dart:ui' as ui;
// ignore_for_file: prefer_initializing_formals

import 'package:flutter/foundation.dart';

import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/agent/agent_conversation_history_dialog.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/builtin_agent_controller.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_lore_provider.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/platform/editor_file_picker.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/preview_runner/story_preview_service.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/shared/shared.dart';
import 'package:arknights_story_player/story_player/data/asset_store.dart';
import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/ui/stage_frame_painter.dart';

/// 助手面板单层头部状态灯。
enum AgentPanelHeaderStatus { idle, running, awaitingConfirm, error }

/// 把编辑器与内置 Agent 控制器桥接给 `AgentChatPanel` 的控制器。
///
/// 页面只保留布局与弹层，会话生命周期和补丁工作副本动作集中在这里。
class EditorAgentBridge extends ChangeNotifier {
  EditorAgentBridge({
    required EditorStorage storage,
    required AssetStore store,
    required EditorActiveContext Function() activeContextProvider,
    required void Function(EditorProject project) onProjectMerged,
    required void Function(EditorProject project) onProjectSavedAsNew,
    required Future<void> Function(EditorProject workingCopy) onPlayWorkingCopy,
    required void Function(EditorProject original, EditorProject workingCopy)
    onCompareBeforeAfter,
    required void Function(List<String> issues) onLocateIssue,
    required void Function(String message, {bool isError}) onNotice,
    AiSettingsRepository? aiSettingsRepository,
    ChatModelAdapter? chatModelAdapter,
    ImageGenService? imageGenService,
    AgentSessionStore? agentSessionStore,
    StoryPreviewService? previewService,
    EditorPreviewResources? previewResources,
    Future<EditorMaterialIndex> Function()? materialIndexProvider,
    Future<MediaCatalog> Function()? catalogProvider,
    Future<PickAgentAttachmentsResult> Function({int maxCount})?
    attachmentPicker,
    void Function(
      EditorProject next, {
      required String turnId,
      required String summary,
      required List<String> affectedBeatRefs,
    })?
    onLivePatchApplied,
    FutureOr<void> Function()? onBeforePatchApply,
    void Function(String turnId)? onUndoTurnRequested,
    void Function(EditorProject restored)? onSnapshotRestored,
    void Function(List<String> beatRefs)? onLocateBeatRefs,
    VoidCallback? onTurnFinished,
    bool Function()? canStartNewRun,
    String? Function()? startRunBlockedReason,
    VoidCallback? onRunStarting,
    FutureOr<void> Function()? onTakeOverFromMcp,
    EditorLoreProvider? loreProvider,
    this.onOpenAiSettings,
  }) : _previewService = previewService,
       _previewResources = previewResources,
       _storage = storage,
       _assetLimit = (() => store.playbackSettings.editorAssetLimitBytes),
       _activeContextProvider = activeContextProvider,
       _onProjectMerged = onProjectMerged,
       _onProjectSavedAsNew = onProjectSavedAsNew,
       _onPlayWorkingCopy = onPlayWorkingCopy,
       _onCompareBeforeAfter = onCompareBeforeAfter,
       _onLocateIssue = onLocateIssue,
       _onNotice = onNotice,
       _materialIndexProvider = materialIndexProvider,
       _catalogProvider = catalogProvider,
       _attachmentPicker = attachmentPicker ?? pickAgentAttachments,
       _onLivePatchApplied = onLivePatchApplied,
       _onBeforePatchApply = onBeforePatchApply,
       _onUndoTurnRequested = onUndoTurnRequested,
       _onSnapshotRestored = onSnapshotRestored,
       _onLocateBeatRefs = onLocateBeatRefs,
       _onTurnFinished = onTurnFinished,
       _canStartNewRun = canStartNewRun,
       _startRunBlockedReason = startRunBlockedReason,
       _onRunStarting = onRunStarting,
       _onTakeOverFromMcp = onTakeOverFromMcp,
       _settingsRepository =
           aiSettingsRepository ??
           AiSettingsRepository(
             store: store,
             secretStore: MemoryAiSecretStore(),
           ),
       _ownsSettingsRepository = aiSettingsRepository == null,
       _modelAdapter = chatModelAdapter ?? const DartanticChatModelAdapter(),
       _imageGenService = imageGenService ?? ImageGenService(),
       _loreProvider = loreProvider,
       _sessionStore = agentSessionStore ?? MemoryAgentSessionStore() {
    if (_ownsSettingsRepository) {
      unawaited(_loadSettingsSafely());
    }
  }

  final EditorStorage _storage;
  final int Function() _assetLimit;
  final EditorActiveContext Function() _activeContextProvider;
  final void Function(EditorProject project) _onProjectMerged;
  final void Function(EditorProject project) _onProjectSavedAsNew;
  final Future<void> Function(EditorProject workingCopy) _onPlayWorkingCopy;
  final void Function(EditorProject original, EditorProject workingCopy)
  _onCompareBeforeAfter;
  final void Function(List<String> issues) _onLocateIssue;
  final void Function(String message, {bool isError}) _onNotice;
  final AiSettingsRepository _settingsRepository;
  final bool _ownsSettingsRepository;
  final ChatModelAdapter _modelAdapter;
  final ImageGenService _imageGenService;
  final AgentSessionStore _sessionStore;
  final EditorLoreProvider? _loreProvider;
  final StoryPreviewService? _previewService;
  final EditorPreviewResources? _previewResources;
  StageBundleResources? _bundleResources;
  Future<StageBundleResources?>? _bundleResourcesFuture;
  final Future<EditorMaterialIndex> Function()? _materialIndexProvider;
  final Future<MediaCatalog> Function()? _catalogProvider;
  final Future<PickAgentAttachmentsResult> Function({int maxCount})
  _attachmentPicker;
  final void Function(
    EditorProject next, {
    required String turnId,
    required String summary,
    required List<String> affectedBeatRefs,
  })?
  _onLivePatchApplied;
  final FutureOr<void> Function()? _onBeforePatchApply;
  final void Function(String turnId)? _onUndoTurnRequested;
  final void Function(EditorProject restored)? _onSnapshotRestored;
  final void Function(List<String> beatRefs)? _onLocateBeatRefs;
  final VoidCallback? _onTurnFinished;
  final bool Function()? _canStartNewRun;
  final String? Function()? _startRunBlockedReason;
  final VoidCallback? _onRunStarting;
  final FutureOr<void> Function()? _onTakeOverFromMcp;

  /// 打开 AI 设置页的可选回调；未注入时底栏隐藏「管理模型配置」入口。
  final VoidCallback? onOpenAiSettings;

  EditorWorkspaceService? _workspace;
  BuiltinAgentController? _controller;
  EditorProject? _originalProject;
  int _bindGeneration = 0;
  String? _bindingProjectId;
  EditorProject? _pendingManualProject;
  int _manualSyncEpoch = 0;
  bool _disposed = false;
  bool _busy = false;
  bool _preparingSend = false;
  String? _lastActionMessage;
  bool _lastActionIsError = false;
  String? _lastErrorText;
  Timer? _bindTimeoutTimer;
  bool _hasRollbackSnapshot = false;
  bool _materialsTimedOut = false;
  String? _materialsDiagnostic;
  final List<AgentAttachmentDraft> _draftAttachments = [];
  final Set<String> _highlightedBeatRefs = <String>{};
  int _draftSeq = 0;

  /// 各供应商是否已录入 API Key 的轻量缓存，随设置加载与模型切换刷新。
  Map<String, bool> _providerKeyStatuses = const <String, bool>{};

  EditorWorkspaceService? get workspace => _workspace;
  EditorProject? get originalProject => _originalProject;
  BuiltinAgentController? get controller => _controller;
  bool get isReady => _workspace != null && _controller != null;
  String? get boundProjectId =>
      _workspace?.projectId ?? _bindingProjectId ?? _originalProject?.id;
  String get boundProjectTitle =>
      _workspace?.project.title ?? _originalProject?.title ?? '';
  bool get isActiveInBackground => isRunning || _preparingSend;

  /// 仅在作品于目录页重命名时同步展示标题，不改动工作副本与版本号。
  void updateBoundProjectTitle(String title) {
    if (_disposed) return;
    final original = _originalProject;
    if (original != null && original.title != title) {
      _originalProject = original.copyWith(title: title);
      notifyListeners();
    }
  }

  /// 判断当前工作区作品是否就是传入的同一快照对象，避免无意义递增版本。
  bool isSameProjectSnapshot(EditorProject project) =>
      _workspace != null &&
      _workspace!.projectId == project.id &&
      identical(_workspace!.project, project);

  /// 本次绑定是否因读取官方素材超时而降级为空目录。
  bool get materialsTimedOut => _materialsTimedOut;

  /// 素材索引或目录加载失败的诊断信息；正常时为空。
  String? get materialsDiagnostic => _materialsDiagnostic;
  bool get isBusy => _busy;
  bool get canManageConversations =>
      !_busy &&
      !_preparingSend &&
      (_controller?.canManageConversations ?? false);
  bool get hasRollbackSnapshot => _hasRollbackSnapshot;
  String? get lastActionMessage => _lastActionMessage;
  bool get lastActionIsError => _lastActionIsError;
  Set<String> get highlightedBeatRefs =>
      Set<String>.unmodifiable(_highlightedBeatRefs);
  List<AgentAttachmentDraft> get draftAttachments =>
      List<AgentAttachmentDraft>.unmodifiable(_draftAttachments);
  List<AgentConversationSummary> get conversations =>
      _controller?.conversations ?? const [];
  String? get activeConversationId => _controller?.activeConversationId;
  String get activeConversationTitle {
    final title = _controller?.activeConversationSummary?.title.trim() ?? '';
    return title.isNotEmpty ? title : '剧情助手';
  }

  bool get hasStaleProjectRevisionNotice =>
      _controller?.hasExternalProjectChange ?? false;

  AgentConversationHistoryViewState get conversationHistoryState =>
      AgentConversationHistoryViewState(
        items: [
          for (final item in conversations)
            AgentConversationHistoryItem(
              id: item.id,
              title: item.title.trim().isEmpty ? '新对话' : item.title,
              updatedAt: item.updatedAt,
              turnCount: item.turnCount,
              messageCount: item.messageCount,
              previewText: item.previewText,
              hasCompressedHistory: item.hasCompressedHistory,
            ),
        ],
        activeConversationId: activeConversationId,
        maxConversations: maxConversationsPerProject,
        isBusy: !canManageConversations,
      );

  void dismissStaleProjectRevisionNotice() {
    _controller?.dismissExternalProjectChangeNotice();
  }

  /// 是否已配置可用的对话模型；未配置时面板内给出引导。
  bool get isChatConfigured {
    final chat = _settingsRepository.current.chat;
    return chat.enabled &&
        chat.baseUrl.trim().isNotEmpty &&
        chat.modelId.trim().isNotEmpty;
  }

  /// 当前激活对话模型已录入的自定义思考强度候选列表；未开启思考时返回空列表。
  List<String> get activeModelReasoningEfforts {
    final profile = _settingsRepository.current.chat.activeModelProfile;
    if (profile == null || !profile.supportsThinking) return const [];
    return profile.reasoningEfforts;
  }

  /// 当前激活对话模型的思考强度取值；空串表示自动（不传）。
  String get activeModelReasoningEffort {
    final profile = _settingsRepository.current.chat.activeModelProfile;
    if (profile == null || !profile.supportsThinking) return '';
    return profile.reasoningEffort;
  }

  /// 底栏快捷模型切换候选：按 sortOrder 稳定排序并展开各供应商已配置模型。
  List<AgentModelSwitchOption> get modelSwitchOptions {
    final indexed = _settingsRepository.current.chat.effectiveProviders.indexed
        .toList();
    indexed.sort((a, b) {
      final byOrder = a.$2.sortOrder.compareTo(b.$2.sortOrder);
      return byOrder != 0 ? byOrder : a.$1.compareTo(b.$1);
    });
    final options = <AgentModelSwitchOption>[];
    for (final (_, provider) in indexed) {
      final modelIds = <String>[...provider.modelProfiles.keys];
      final active = provider.activeModelId.trim();
      if (active.isNotEmpty && !modelIds.contains(active)) {
        modelIds.insert(0, active);
      }
      if (modelIds.isEmpty) continue;
      for (final modelId in modelIds) {
        final profile = provider.profileFor(modelId);
        final displayName = profile?.displayName.trim() ?? '';
        options.add(
          AgentModelSwitchOption(
            value: '${provider.id}::$modelId',
            providerId: provider.id,
            providerLabel: provider.displayName,
            modelId: modelId,
            modelLabel: displayName.isEmpty ? modelId : displayName,
            protocolLabel: provider.protocol.shortLabel,
            supportsVision:
                profile?.supportsVision ?? provider.effectiveSupportsVision,
            hasApiKey: _providerKeyStatuses[provider.id] ?? true,
          ),
        );
      }
    }
    return options;
  }

  /// 当前激活供应商与模型的组合值；未配置模型时返回 null。
  String? get activeModelSwitchValue {
    final provider = _settingsRepository.current.chat.activeProvider;
    final providerId = provider.id.trim();
    final modelId = provider.activeModelId.trim();
    if (providerId.isEmpty || modelId.isEmpty) return null;
    return '$providerId::$modelId';
  }

  /// 当前模型不支持图片且草稿中暂存了图片附件时的提示。
  String? get modelSwitchNotice {
    if (_settingsRepository.current.chat.effectiveSupportsVision) return null;
    final hasImageDraft = _draftAttachments.any((draft) {
      final mime = draft.mimeType?.trim().toLowerCase();
      if (mime != null && mime.startsWith('image/')) return true;
      final inferred = inferAgentAttachmentMimeType(draft.fileName);
      return inferred != null && inferred.startsWith('image/');
    });
    if (!hasImageDraft) return null;
    return '当前模型不支持图片输入，已暂存的图片附件不会发送给模型。';
  }

  /// 从对话输入区快捷切换并持久化当前激活模型的思考强度。
  Future<void> setActiveModelReasoningEffort(String effort) async {
    final chat = _settingsRepository.current.chat;
    final profile = chat.activeModelProfile;
    if (profile == null || !profile.supportsThinking) return;
    final trimmed = effort.trim();
    if (trimmed == profile.reasoningEffort.trim()) return;
    final nextEfforts =
        trimmed.isNotEmpty && !profile.reasoningEfforts.contains(trimmed)
        ? List<String>.unmodifiable([...profile.reasoningEfforts, trimmed])
        : profile.reasoningEfforts;
    final updatedProfile = profile.copyWith(
      reasoningEfforts: nextEfforts,
      reasoningEffort: trimmed,
    );
    final nextProfiles = Map<String, AiModelProfile>.from(chat.modelProfiles)
      ..[profile.modelId] = updatedProfile;
    await _settingsRepository.saveChatProvider(
      chat.activeProvider.copyWith(
        modelProfiles: Map<String, AiModelProfile>.unmodifiable(nextProfiles),
      ),
    );
    if (!_disposed) notifyListeners();
  }

  /// 切换当前激活的对话供应商与模型；运行期间忽略以避免中途更换配置。
  Future<void> switchActiveModel(AgentModelSwitchOption option) async {
    if (isRunning) return;
    try {
      await _settingsRepository.setActiveChatProvider(
        option.providerId,
        modelId: option.modelId,
      );
    } catch (_) {
      _setNotice('切换对话模型失败，请稍后重试', isError: true);
      return;
    }
    var hasKey = _providerKeyStatuses[option.providerId] ?? true;
    try {
      hasKey = await _settingsRepository.hasProviderApiKey(option.providerId);
    } catch (_) {
      // 密钥状态读取失败时保留旧缓存，不阻断模型切换。
    }
    _providerKeyStatuses = Map<String, bool>.unmodifiable({
      ..._providerKeyStatuses,
      option.providerId: hasKey,
    });
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadAiSettingsSnapshot() async {
    try {
      await _settingsRepository.loadSettings();
      final statuses = await _settingsRepository.readProviderKeyStatuses();
      if (!_disposed) {
        _providerKeyStatuses = statuses;
      }
    } catch (_) {
      if (!_disposed) {
        _providerKeyStatuses = const <String, bool>{};
      }
    }
  }

  /// 重新读取 AI 设置与各供应商密钥状态，供设置变更后刷新模型切换器。
  Future<void> refreshAiSettings() async {
    await _loadAiSettingsSnapshot();
    if (!_disposed) notifyListeners();
  }

  Future<void> _loadSettingsSafely() async {
    await refreshAiSettings();
  }

  Future<void>? loadSettingsIfNeeded() async {
    await refreshAiSettings();
  }

  Future<EditorMaterialIndex?> _loadMaterialIndexSafely() async {
    final provider = _materialIndexProvider;
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      // 官方素材库不可用时降级为空索引，不影响编辑器正常打开。
      return null;
    }
  }

  Future<MediaCatalog?> _loadCatalogSafely() async {
    final provider = _catalogProvider;
    if (provider == null) return null;
    try {
      return await provider();
    } catch (_) {
      // 素材目录读取失败时降级，后续按需重试。
      return null;
    }
  }

  static const _previewPrepareTimeout = Duration(seconds: 12);

  Future<StageBundleResources?> _loadBundleResourcesSafely() {
    final existing = _bundleResources;
    if (existing != null) return Future.value(existing);
    final pending = _bundleResourcesFuture ??= () async {
      try {
        final loaded = await StageBundleResources.load();
        if (_disposed) {
          loaded.dispose();
          return null;
        }
        _bundleResources = loaded;
        return loaded;
      } catch (_) {
        return null;
      }
    }();
    return pending;
  }

  /// 按当前作品准备带真实纹理与舞台资源的离屏渲染上下文；超时或异常时返回 null 交由无纹理路径降级。
  Future<PreviewPreparedStage?> _prepareAgentPreviewStage(
    PreviewRequest request,
    PreviewCancellationToken token,
  ) async {
    final resources = _previewResources;
    if (resources == null || _disposed || token.isCancelled) return null;
    final CompiledProject compiled;
    try {
      compiled = request.project.compile();
    } on FormatException {
      return null;
    }
    var active = true;
    final prepareFuture = resources.prepare(
      request.project,
      compiled,
      end: compiled.script.commands.length,
      audible: false,
      active: () => active && !_disposed && !token.isCancelled,
    );
    final PreparedStage prepared;
    try {
      prepared = await prepareFuture.timeout(
        _previewPrepareTimeout,
        onTimeout: () {
          active = false;
          throw TimeoutException('离屏试播纹理准备超时');
        },
      );
    } on TimeoutException {
      return null;
    } catch (_) {
      active = false;
      return null;
    }
    if (_disposed || token.isCancelled) {
      prepared.dispose();
      return null;
    }
    final bundle = await _loadBundleResourcesSafely();
    if (_disposed || token.isCancelled) {
      prepared.dispose();
      return null;
    }
    var hasVisualMediaRef = false;
    prepared.catalog.collect(
      compiled.script,
      <String>[],
      onReference: (_, ref) {
        if (ref.kind != AssetKind.music &&
            ref.kind != AssetKind.sfx &&
            ref.kind != AssetKind.video &&
            ref.files.isNotEmpty) {
          hasVisualMediaRef = true;
        }
      },
    );
    if (!hasVisualMediaRef) {
      hasVisualMediaRef = compiled.script.commands.any(
        (c) =>
            (c.tag == 'bgeffect' || c.tag == 'effect') &&
            c.value('name').isNotEmpty,
      );
    }
    final hasMissingTexture = prepared.warnings.any(
      (warning) =>
          warning.message.contains('无法加载图片') ||
          warning.message.contains('无法加载特效'),
    );
    // 纯对白作品本身没有图片/特效引用，只要资源准备正常完成即可真实绘制对白框与舞台。
    final canRenderRealFrame =
        prepared.textures.isNotEmpty ||
        (!hasVisualMediaRef && !hasMissingTexture);
    final painter = StageFramePainter(
      catalog: prepared.catalog,
      textures: prepared.textures,
      slideMask: bundle?.slideMask,
      slideMaskShader: bundle?.slideMaskShader,
      sprites: bundle?.sprites ?? const {},
      fontFamily: bundle?.fontFamily ?? StageBundleResources.defaultFontFamily,
    );
    return PreviewPreparedStage(
      renderer: StagePreviewFrameRenderer(
        painter: painter,
        hasVisualAssets: canRenderRealFrame,
      ),
      catalog: prepared.catalog,
      effectAssets: prepared.engine.effectAssets,
      characterArtSize: (key) {
        final art = prepared.catalog.character(key);
        return art == null ? null : ui.Offset(art.size.width, art.size.height);
      },
      imageNaturalWidth: (key) => prepared
          .textures[prepared.catalog.image(key, cg: true)]
          ?.width
          .toDouble(),
      warnings: [for (final warning in prepared.warnings) warning.message],
      onDispose: prepared.dispose,
    );
  }

  StoryPreviewService _buildFallbackPreviewService(
    MediaCatalog? catalog, {
    EditorMaterialIndex? materialIndex,
  }) {
    // 未注入 previewResources 或纹理准备失败时回退无纹理渲染器，避免全黑假帧误导视觉模型。
    return StoryPreviewService(
      renderer: catalog == null
          ? null
          : StagePreviewFrameRenderer.basic(catalog: catalog),
      stagePreparer: _previewResources == null
          ? null
          : _prepareAgentPreviewStage,
      catalog: catalog,
      characterNameResolver: materialIndex == null
          ? null
          : (key) {
              final label = materialIndex
                  .describe(type: FieldType.character, key: key)
                  .label
                  .trim();
              if (label.isEmpty || label == key) return null;
              return label;
            },
    );
  }

  Future<List<Object?>> _loadMaterialsWithTimeout() {
    final completer = Completer<List<Object?>>();
    _bindTimeoutTimer?.cancel();
    _materialsTimedOut = false;
    final timer = Timer(const Duration(seconds: 8), () {
      if (!completer.isCompleted) {
        _materialsTimedOut = true;
        _materialsDiagnostic = '素材索引与目录加载超过 8 秒，本次绑定降级为空目录';
        completer.complete(const <Object?>[null, null]);
      }
    });
    _bindTimeoutTimer = timer;
    Future.wait<Object?>([_loadMaterialIndexSafely(), _loadCatalogSafely()])
        .then(
          (result) {
            if (identical(_bindTimeoutTimer, timer)) {
              _bindTimeoutTimer = null;
            }
            timer.cancel();
            if (!completer.isCompleted) {
              final notes = <String>[
                if (_materialIndexProvider != null && result[0] == null)
                  '官方素材索引不可用',
                if (_catalogProvider != null && result[1] == null) '素材目录不可用',
              ];
              if (notes.isNotEmpty) _materialsDiagnostic = notes.join('；');
              completer.complete(result);
            }
          },
          onError: (error) {
            if (identical(_bindTimeoutTimer, timer)) {
              _bindTimeoutTimer = null;
            }
            timer.cancel();
            _materialsDiagnostic = '素材索引与目录加载失败：$error';
            if (!completer.isCompleted) {
              completer.complete(const <Object?>[null, null]);
            }
          },
        );
    return completer.future;
  }

  void _cancelBindTimeout() {
    _bindTimeoutTimer?.cancel();
    _bindTimeoutTimer = null;
  }

  Future<Uint8List?> _loadOfficialAssetThumbnail(
    String refId, {
    required MediaCatalog? loadedCatalog,
    required int generation,
  }) async {
    final resources = _previewResources;
    final trimmed = refId.trim();
    if (resources == null ||
        trimmed.isEmpty ||
        _disposed ||
        generation != _bindGeneration) {
      return null;
    }
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    Duration remaining() => deadline.difference(DateTime.now());
    MediaCatalog? catalog = loadedCatalog;
    if (catalog == null) {
      final left = remaining();
      if (left <= Duration.zero) return null;
      try {
        catalog = await resources.pickerCatalog().timeout(left);
      } catch (_) {
        return null;
      }
    }
    if (_disposed || generation != _bindGeneration) return null;
    final candidates = <Uri>[];
    final characterBody = catalog.character(trimmed)?.body;
    if (characterBody != null) {
      candidates.add(characterBody);
    } else if (catalog.backgroundPpu.containsKey(trimmed.toLowerCase())) {
      candidates.add(catalog.image(trimmed, cg: false));
    } else {
      candidates.add(catalog.image(trimmed, cg: false));
      candidates.add(catalog.image(trimmed, cg: true));
    }
    for (final uri in candidates) {
      if (_disposed || generation != _bindGeneration) return null;
      final left = remaining();
      if (left <= Duration.zero) return null;
      try {
        final bytes = await resources.store.loadTransient(uri).timeout(left);
        if (bytes.isNotEmpty && detectImageMimeType(bytes) != null) {
          return bytes;
        }
      } catch (_) {
        // 单个候选失败或超时时继续尝试下一候选，最终返回 null 优雅降级。
      }
    }
    return null;
  }

  Future<void> bindProject(EditorProject project) async {
    final generation = ++_bindGeneration;
    _cancelBindTimeout();
    _materialsTimedOut = false;
    _materialsDiagnostic = null;
    _originalProject = project;
    _bindingProjectId = project.id;
    _pendingManualProject = null;
    final bindStartEpoch = _manualSyncEpoch;
    _highlightedBeatRefs.clear();
    _hasRollbackSnapshot = false;
    await _detachController();
    _workspace = null;
    final settingsFuture = _loadAiSettingsSnapshot();
    try {
      final loaded = await _loadMaterialsWithTimeout();
      if (_disposed || generation != _bindGeneration) return;
      var effectiveSessionStore = _sessionStore;
      String? sessionFallbackError;
      EditorWorkspaceService workspace;
      try {
        workspace = await EditorWorkspaceService.open(
          project: project,
          sessionStore: effectiveSessionStore,
          assetLimitProvider: _assetLimit,
          repository: EditorStorageWorkspaceRepository(_storage),
          materialIndex: loaded[0] as EditorMaterialIndex?,
          catalog: loaded[1] as MediaCatalog?,
        );
      } catch (error) {
        if (_disposed || generation != _bindGeneration) return;
        // 会话存储异常时降级为空白内存会话，防止作品助手永久卡在「正在准备」。
        effectiveSessionStore = MemoryAgentSessionStore();
        sessionFallbackError = '读取历史会话失败，已以空白会话打开：$error';
        workspace = await EditorWorkspaceService.open(
          project: project,
          sessionStore: effectiveSessionStore,
          assetLimitProvider: _assetLimit,
          repository: EditorStorageWorkspaceRepository(_storage),
          materialIndex: loaded[0] as EditorMaterialIndex?,
          catalog: loaded[1] as MediaCatalog?,
        );
      }
      if (_disposed || generation != _bindGeneration) return;
      _workspace = workspace;
      _bindingProjectId = null;
      var effectiveProject = project;
      final pendingManual = _pendingManualProject;
      _pendingManualProject = null;
      if (pendingManual != null &&
          _manualSyncEpoch != bindStartEpoch &&
          pendingManual.id == workspace.projectId) {
        try {
          workspace.syncExternalProject(pendingManual, bumpRevision: true);
          effectiveProject = pendingManual;
        } catch (_) {
          // 同步失败时保留原始 project，避免绑定流程被手动同步异常阻断。
        }
      }
      _originalProject = effectiveProject;
      try {
        _hasRollbackSnapshot =
            (await workspace.listRollbackSnapshots()).isNotEmpty;
      } catch (_) {
        _hasRollbackSnapshot = false;
      }
      if (_disposed || generation != _bindGeneration) return;
      final controller = BuiltinAgentController(
        workspace: workspace,
        previewService:
            _previewService ??
            _buildFallbackPreviewService(
              loaded[1] as MediaCatalog?,
              materialIndex: loaded[0] as EditorMaterialIndex?,
            ),
        imageGenService: _imageGenService,
        sessionStore: effectiveSessionStore,
        modelAdapter: _modelAdapter,
        loreProvider: _loreProvider,
        settingsProvider: () => _settingsRepository.current,
        chatApiKeyProvider: _settingsRepository.readChatApiKey,
        imageApiKeyProvider: _settingsRepository.readImageApiKey,
        activeContextProvider: () => _activeContextProvider(),
        assetThumbnailLoader: _previewResources == null
            ? null
            : (key) => _loadOfficialAssetThumbnail(
                key,
                loadedCatalog: loaded[1] as MediaCatalog?,
                generation: generation,
              ),
        onBeforeFirstWriteInSession: () async {
          try {
            await workspace.saveRollbackSnapshot(label: 'session_start');
            _hasRollbackSnapshot = true;
            if (!_disposed) notifyListeners();
          } catch (_) {
            // 快照写入失败不能阻断正常写入，面板仅不再提示可恢复。
          }
        },
        onBeforePatchApply: _onBeforePatchApply,
        onPatchCommitted: (outcome, turnId, summary) {
          if (_disposed || generation != _bindGeneration) return;
          _originalProject = outcome.project;
          final affected = _extractBeatRefs(outcome);
          _highlightedBeatRefs.addAll(affected);
          _onLivePatchApplied?.call(
            outcome.project,
            turnId: turnId,
            summary: summary,
            affectedBeatRefs: affected,
          );
          notifyListeners();
        },
        onTurnCompleted: (turnId, summary) {
          if (_disposed || generation != _bindGeneration) return;
          _onTurnFinished?.call();
          notifyListeners();
        },
      );
      _controller = controller;
      controller.addListener(_onControllerChanged);
      try {
        await controller.restoreFromStore();
      } catch (_) {
        // 会话记录损坏时从空白历史继续，不影响编辑。
      }
      await settingsFuture;
      if (_disposed || generation != _bindGeneration) return;
      _lastActionMessage = null;
      _lastErrorText = sessionFallbackError;
      _attachWritableSession(workspace);
      notifyListeners();
    } catch (error) {
      if (_disposed || generation != _bindGeneration) return;
      _lastErrorText = '初始化剧情助手失败：$error';
      notifyListeners();
    } finally {
      if (!_disposed &&
          generation == _bindGeneration &&
          _bindingProjectId == project.id) {
        _bindingProjectId = null;
        _pendingManualProject = null;
      }
    }
  }

  List<String> _extractBeatRefs(PatchOutcome outcome) {
    final refs = outcome.refs;
    final result = <String>[];
    for (final ref in outcome.affectedRefs) {
      final beatLocation = refs.beatLocation(ref);
      final commandLocation = beatLocation == null
          ? refs.commandLocation(ref)
          : null;
      final scene = beatLocation?.scene ?? commandLocation?.scene;
      final beat = beatLocation?.beat ?? commandLocation?.beat;
      if (scene == null || beat == null) continue;
      final beatRef = refs.beatRefAt(scene, beat);
      if (beatRef == null) continue;
      if (!result.contains(beatRef)) result.add(beatRef);
    }
    return result;
  }

  Future<void> unbind() async {
    _bindGeneration++;
    _bindingProjectId = null;
    _pendingManualProject = null;
    _cancelBindTimeout();
    _materialsTimedOut = false;
    _materialsDiagnostic = null;
    await _detachController();
    _workspace = null;
    _originalProject = null;
    _lastActionMessage = null;
    _lastActionIsError = false;
    _lastErrorText = null;
    _draftAttachments.clear();
    _highlightedBeatRefs.clear();
    _hasRollbackSnapshot = false;
    notifyListeners();
  }

  Future<void> _detachController() async {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      try {
        controller.stop();
      } catch (_) {}
      controller.dispose();
    }
  }

  void _onControllerChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  void _attachWritableSession(EditorWorkspaceService workspace) {
    final writer = workspace.currentWriter;
    if (writer != null &&
        writer.ownerKind == EditorSessionOwnerKind.builtinAgent &&
        writer.permission.canWrite) {
      _controller?.attachSession(writer);
      return;
    }
    if (writer != null) return;
    try {
      final session = workspace.openSession(
        ownerKind: EditorSessionOwnerKind.builtinAgent,
        permission: const SessionPermission.readWrite(),
      );
      _controller?.attachSession(session);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
    }
  }

  EditorSession? _activeWriterSession() {
    final workspace = _workspace;
    if (workspace == null) return null;
    final writer = workspace.currentWriter;
    if (writer != null &&
        writer.ownerKind == EditorSessionOwnerKind.builtinAgent &&
        writer.permission.canWrite) {
      return writer;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // AgentChatPanel 视图模型
  // ---------------------------------------------------------------------------

  String get workingCopyName {
    final title = _originalProject?.title;
    if (title == null || title.isEmpty) return '工作副本';
    return '$title · 工作副本';
  }

  String get writableScopeLabel => '全作品';

  EditorActiveContext? get activeContext {
    if (!isReady) return null;
    final context = _activeContextProvider();
    if (context.sceneRef == null &&
        context.beatRef == null &&
        context.commandRefs.isEmpty) {
      return null;
    }
    return context;
  }

  BuiltinAgentRunState get runState =>
      _controller?.state ?? BuiltinAgentRunState.idle;

  bool get isRunning =>
      runState == BuiltinAgentRunState.running ||
      runState == BuiltinAgentRunState.awaitingImageConfirmation ||
      runState == BuiltinAgentRunState.awaitingAttachmentConfirmation;

  /// 是否正在后台执行模型调用或工具（排除等待用户确认的暂停态）。
  bool get isWorking => runState == BuiltinAgentRunState.running;

  AgentPanelHeaderStatus get headerStatus {
    if (runState == BuiltinAgentRunState.awaitingImageConfirmation ||
        runState == BuiltinAgentRunState.awaitingAttachmentConfirmation) {
      return AgentPanelHeaderStatus.awaitingConfirm;
    }
    if (runState == BuiltinAgentRunState.running) {
      return AgentPanelHeaderStatus.running;
    }
    if (runState == BuiltinAgentRunState.failed ||
        _lastErrorText != null ||
        (_controller?.lastError != null &&
            runState == BuiltinAgentRunState.idle)) {
      return AgentPanelHeaderStatus.error;
    }
    return AgentPanelHeaderStatus.idle;
  }

  String get statusLabel {
    if (_lastErrorText != null && runState == BuiltinAgentRunState.idle) {
      return '待处理';
    }
    return switch (runState) {
      BuiltinAgentRunState.idle => '空闲',
      BuiltinAgentRunState.running => switch (_controller) {
        final c?
            when c.activeToolName != null && c.activeToolName!.isNotEmpty =>
          '正在${_toolLabel(c.activeToolName!)}',
        final c? when c.streamingAssistantText.trim().isNotEmpty => '正在生成回复',
        _ => '正在检查并修改工作副本',
      },
      BuiltinAgentRunState.awaitingImageConfirmation => '等待确认生图',
      BuiltinAgentRunState.awaitingAttachmentConfirmation => '等待确认附件用途',
      BuiltinAgentRunState.stopped => '已停止',
      BuiltinAgentRunState.failed => '运行失败',
      BuiltinAgentRunState.completed => '已交付',
    };
  }

  String? get errorText => _controller?.lastError ?? _lastErrorText;

  String? get noticeText => _controller?.lastNotice;

  List<AgentChatMessageView> get messageViews {
    final controller = _controller;
    if (controller == null) return const [];
    final views = <AgentChatMessageView>[];
    final messages = controller.messages;
    final activeTool =
        controller.state == BuiltinAgentRunState.running &&
            controller.activeToolName != null &&
            controller.activeToolName!.isNotEmpty
        ? controller.activeToolName!
        : null;
    _ActivityDraft? draft;

    void flush({required bool isLast}) {
      final current = draft;
      draft = null;
      if (current == null) return;
      final running = isLast && activeTool != null;
      final steps = List<AgentActivityStep>.of(current.steps);
      final shortLabels = List<String>.of(current.shortLabels);
      if (running) {
        steps.add(
          AgentActivityStep(
            id: 'active-tool',
            label: _toolLabel(activeTool),
            status: AgentActivityStepStatus.running,
          ),
        );
        shortLabels.add(_toolShort(activeTool));
      }
      if (steps.isEmpty) return;
      final summary = _activitySummary(
        shortLabels: shortLabels,
        stepCount: steps.length,
        running: running,
      );
      views.add(
        AgentChatMessageView(
          id: 'act-${current.startIndex}',
          role: AgentChatRole.system,
          body: '',
          activityGroup: AgentActivityGroup(
            id: 'act-${current.startIndex}',
            summary: summary,
            steps: steps,
            isRunning: running,
            hasWarning: steps.any(
              (step) =>
                  step.status == AgentActivityStepStatus.warning ||
                  step.status == AgentActivityStepStatus.failed,
            ),
          ),
        ),
      );
    }

    for (var i = 0; i < messages.length; i++) {
      final message = messages[i];
      if (_isVisibleUser(message)) {
        flush(isLast: false);
        views.add(
          AgentChatMessageView(
            id: 'msg-$i',
            role: AgentChatRole.user,
            body: _stripLegacyUserMetadata(message.text),
            attachments: _userAttachmentsFor(controller, message),
          ),
        );
        continue;
      }
      if (_isVisibleAssistant(message)) {
        flush(isLast: false);
        views.add(
          AgentChatMessageView(
            id: 'msg-$i',
            role: AgentChatRole.assistant,
            body: message.text,
          ),
        );
        continue;
      }
      final step = _internalStep(message, i);
      if (step == null) continue;
      draft ??= _ActivityDraft(i);
      draft!.steps.add(step.$1);
      draft!.shortLabels.add(step.$2);
    }
    if (draft == null && activeTool != null) {
      draft = _ActivityDraft(messages.length);
    }
    flush(isLast: true);

    if (controller.state == BuiltinAgentRunState.running &&
        controller.streamingAssistantText.trim().isNotEmpty) {
      views.add(
        AgentChatMessageView(
          id: 'streaming-assistant',
          role: AgentChatRole.assistant,
          body: controller.streamingAssistantText,
        ),
      );
    }

    final proposal = controller.activeImageProposal;
    if (proposal != null) {
      final result = controller.lastImageGenResult;
      final matchesResult = result?.proposal?.proposalId == proposal.proposalId;
      views.add(
        AgentChatMessageView(
          id: 'proposal-${proposal.proposalId}',
          role: AgentChatRole.assistant,
          body: '',
          proposal: proposal,
          proposalImages:
              matchesResult || proposal.status == ImageProposalStatus.completed
              ? controller.lastGeneratedImages
              : const [],
          proposalFailure: matchesResult ? result?.failure : null,
          proposalDownloadHost: proposal.serviceDomain,
        ),
      );
    }
    final attachmentProposal = controller.pendingAttachmentUsageProposal;
    if (attachmentProposal != null) {
      AgentAttachmentDraft? draftAttachment;
      for (final item in _draftAttachments) {
        if (item.id == attachmentProposal.attachmentId) {
          draftAttachment = item;
          break;
        }
      }
      views.add(
        AgentChatMessageView(
          id: 'attachment-proposal-${attachmentProposal.proposalId}',
          role: AgentChatRole.system,
          body: '',
          attachmentUsageProposal: AgentAttachmentUsageProposalView(
            proposalId: attachmentProposal.proposalId,
            fileName: attachmentProposal.fileName,
            mimeType: attachmentProposal.mimeType,
            thumbnailBytes:
                attachmentProposal.thumbnailBytes ??
                draftAttachment?.thumbnailBytes,
            targetBeatRef: attachmentProposal.targetBeatRef,
            assetCategory: attachmentProposal.assetCategory,
            reason: attachmentProposal.reason.trim().isEmpty
                ? null
                : attachmentProposal.reason.trim(),
            statusLabel: '等待确认附件用途',
          ),
        ),
      );
    }
    return views;
  }

  List<AgentAttachmentDraft> _userAttachmentsFor(
    BuiltinAgentController controller,
    AgentChatMessage message,
  ) {
    final items = controller.attachmentsForTurn(message.turnId);
    if (items.isEmpty) return const [];
    return [
      for (final item in items)
        AgentAttachmentDraft(
          id: item.id,
          fileName: item.name,
          sizeBytes: item.sizeBytes,
          mimeType: item.mimeType,
          thumbnailBytes: item.thumbnailBytes,
          usages: item.usages
              .map(
                (usage) => switch (usage) {
                  UserAttachmentUsage.understand =>
                    AttachmentUsage.understandingReference,
                  UserAttachmentUsage.imageReference =>
                    AttachmentUsage.imageReference,
                  UserAttachmentUsage.projectAsset =>
                    AttachmentUsage.addToProject,
                },
              )
              .toSet(),
        ),
    ];
  }

  /// 只读剥离旧版会话记录中混入用户消息正文的内部上下文与附件说明，不回写磁盘。
  String _stripLegacyUserMetadata(String raw) {
    var text = raw.replaceAll('\r\n', '\n');
    const contextHeader = '[当前编辑器上下文]\n';
    if (text.startsWith(contextHeader)) {
      final lines = text.substring(contextHeader.length).split('\n');
      var index = 0;
      while (index < lines.length &&
          RegExp(r'^(sceneRef|beatRef|commandRefs|playheadTimeMs): ')
              .hasMatch(lines[index])) {
        index++;
      }
      text = lines.skip(index).join('\n');
    }
    final attachmentMarker = text.indexOf('\n[用户附件]');
    if (attachmentMarker >= 0) {
      text = text.substring(0, attachmentMarker);
    } else if (text.startsWith('[用户附件]')) {
      text = '';
    }
    text = text.replaceFirst(
      RegExp(r'\n?当前模型不支持图片输入：未附带任何图片字节，画面待人工复核。\s*$'),
      '',
    );
    return text.trim();
  }

  bool _isVisibleUser(AgentChatMessage message) {
    if (message.role != AgentMessageRole.user) return false;
    if (message.displayKind == AgentMessageDisplayKind.userPrompt) return true;
    return message.displayKind == null && message.text.trim().isNotEmpty;
  }

  bool _isVisibleAssistant(AgentChatMessage message) {
    if (message.role != AgentMessageRole.assistant) return false;
    if (message.text.trim().isEmpty) return false;
    if (message.displayKind == AgentMessageDisplayKind.assistantText) {
      return true;
    }
    return message.displayKind == null;
  }

  (AgentActivityStep, String)? _internalStep(
    AgentChatMessage message,
    int index,
  ) {
    final id = 'step-$index';
    if (message.role == AgentMessageRole.tool ||
        message.displayKind == AgentMessageDisplayKind.toolInternal) {
      final toolName = message.toolName ?? '';
      if (message.role == AgentMessageRole.assistant) {
        // 仅有 toolCalls 的空助手消息只是协议包装，不额外刷一条步骤。
        if (message.text.trim().isEmpty) return null;
        return (
          AgentActivityStep(
            id: id,
            label: '整理下一步操作',
            detailJson: _sanitizeDetail(message.text),
          ),
          '规划步骤',
        );
      }
      final error = _toolFailed(message.text);
      final paused = message.text.contains('PAUSED_FOR_');
      return (
        AgentActivityStep(
          id: id,
          label: _toolLabel(toolName),
          status: error
              ? AgentActivityStepStatus.failed
              : paused
              ? AgentActivityStepStatus.warning
              : AgentActivityStepStatus.done,
          detailJson: _sanitizeDetail(message.text),
        ),
        _toolShort(toolName),
      );
    }
    if (message.displayKind == AgentMessageDisplayKind.previewFeedback) {
      final image = message.images.isEmpty ? null : message.images.first;
      return (
        AgentActivityStep(
          id: id,
          label: '试播反馈复核',
          detailJson: _sanitizeDetail(message.text),
          frameBytes: image?.bytes,
          frameTimecode: image?.label,
        ),
        '试播复核',
      );
    }
    final isSystem =
        message.displayKind == AgentMessageDisplayKind.systemNotice ||
        message.role == AgentMessageRole.system;
    if (isSystem) {
      if (message.text.trim().isEmpty) return null;
      final label = _noticeLabel(message.text);
      return (
        AgentActivityStep(
          id: id,
          label: label.$1,
          detailJson: _sanitizeDetail(message.text),
        ),
        label.$2,
      );
    }
    if (message.role == AgentMessageRole.user &&
        message.displayKind == null &&
        message.text.trim().isEmpty) {
      return null;
    }
    if (message.role == AgentMessageRole.assistant &&
        message.text.trim().isNotEmpty) {
      return (
        AgentActivityStep(
          id: id,
          label: '整理内部记录',
          detailJson: _sanitizeDetail(message.text),
        ),
        '内部记录',
      );
    }
    return null;
  }

  bool _toolFailed(String raw) {
    final compact = raw.replaceAll(' ', '');
    return compact.contains('"ok":false') ||
        compact.contains('"success":false') ||
        compact.startsWith('{"error"');
  }

  String _activitySummary({
    required List<String> shortLabels,
    required int stepCount,
    required bool running,
  }) {
    final names = shortLabels.take(4).join('、');
    final suffix = shortLabels.length > 4 ? '等' : '';
    final prefix = running ? '正在执行' : '已完成';
    if (names.isEmpty) return '$prefix $stepCount 步';
    return '$prefix $stepCount 步（$names$suffix）';
  }

  String _sanitizeDetail(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final scrubbed = trimmed.replaceAll(
      RegExp(r'sk-[A-Za-z0-9_\-]{8,}'),
      'sk-***',
    );
    if (scrubbed.length <= 4000) return scrubbed;
    return '${scrubbed.substring(0, 4000)}…（已截断）';
  }

  (String, String) _noticeLabel(String text) {
    // 压缩摘要正文可能自然提到「附件」「生图」，必须先按前缀识别，避免误标步骤类型。
    if (text.startsWith('【历史压缩摘要】')) {
      return ('历史对话压缩摘要', '历史压缩');
    }
    if (text.contains('附件')) return ('确认附件用途', '附件确认');
    if (text.contains('生图')) return ('处理生图提议', '生图确认');
    if (text.contains('交付') || text.contains('终检')) return ('交付前终检', '终检');
    return ('记录任务状态', '状态更新');
  }

  String _toolLabel(String name) => switch (name) {
    'story_read' => '读取分镜结构',
    'story_patch' => '应用修改批次',
    'story_validate' => '静态校验',
    'story_preview' => '离屏试播',
    'asset_search' => '检索素材',
    'asset_preview' => '预览素材',
    'asset_import' => '导入素材',
    'command_catalog' => '查询指令目录',
    'image_propose' => '拟定生图方案',
    'image_generate' => '生成图片',
    'attachment_usage_propose' => '请求确认附件用途',
    'source_read' => '读取原始资料',
    'evidence_read' => '读取试播证据',
    'lore_search' => '检索剧情与档案',
    'lore_read' => '读取剧情与档案',
    _ => '执行内部步骤',
  };

  String _toolShort(String name) => switch (name) {
    'story_read' => '读取结构',
    'story_patch' => '应用修改',
    'story_validate' => '静态校验',
    'story_preview' => '离屏试播',
    'asset_search' => '检索素材',
    'asset_preview' => '预览素材',
    'asset_import' => '导入素材',
    'command_catalog' => '指令目录',
    'image_propose' => '生图方案',
    'image_generate' => '生成图片',
    'attachment_usage_propose' => '附件确认',
    'source_read' => '读取资料',
    'evidence_read' => '试播证据',
    'lore_search' => '检索档案',
    'lore_read' => '读取档案',
    _ => '内部步骤',
  };

  AgentDeliverySummary? get deliverySummary {
    if (_controller?.lastTurnSummary == null) return null;
    final delivery = _controller?.lastDelivery;
    if (delivery == null) return null;
    final statusLabel = switch (delivery.verdict) {
      PreviewVerdict.passed => '通过',
      PreviewVerdict.partial => '部分通过',
      PreviewVerdict.failed => '未通过',
    };
    final summary = delivery.summary.trim();
    final alreadyMentionsReview =
        summary.contains('人工复核') || summary.contains('跳过截图');
    final noteParts = <String>[
      if (summary.isNotEmpty) summary,
      if (delivery.visualPendingReview && !alreadyMentionsReview)
        '视觉检查尚未人工复核，请播放确认。',
    ];
    return AgentDeliverySummary(
      versionLabel: 'v${delivery.revision}',
      statusLabel: statusLabel,
      warnings: delivery.unresolvedIssues,
      visuallyVerified: delivery.visualVerified,
      manualReviewNote: noteParts.isEmpty ? null : noteParts.join(' '),
    );
  }

  /// 只展示确实写入过作品的轮次摘要，避免无改动对话弹出摘要条。
  AgentTurnChangeSummary? get turnSummary {
    final summary = _controller?.lastTurnSummary;
    if (summary == null || summary.patchCount <= 0) return null;
    final statusLabel = switch (summary.verdict) {
      PreviewVerdict.passed => '通过',
      PreviewVerdict.partial => '部分通过',
      PreviewVerdict.failed => '未通过',
    };
    final delivery = _controller?.lastDelivery;
    final alreadyMentionsReview =
        summary.summary.contains('人工复核') || summary.summary.contains('跳过截图');
    final note =
        (delivery?.visualPendingReview ?? false) && !alreadyMentionsReview
        ? '视觉检查尚未人工复核，请播放确认。'
        : null;
    return AgentTurnChangeSummary(
      turnId: summary.turnId,
      patchCount: summary.patchCount,
      summary: summary.summary,
      statusLabel: statusLabel,
      visuallyVerified: summary.visualVerified,
      manualReviewNote: note,
    );
  }

  AgentProposalActions get proposalActions {
    final controller = _controller;
    if (controller == null) return const AgentProposalActions();
    return AgentProposalActions(
      onUpdateProposal: ({String? prompt, int? count, String? size}) =>
          unawaited(
            controller.updateActiveImageProposal(
              prompt: prompt,
              count: count,
              size: size,
            ),
          ),
      onConfirm: () {
        final proposal = controller.pendingImageProposal;
        if (proposal == null) return;
        unawaited(
          controller.confirmPendingProposal(
            confirmationFingerprint: proposal.confirmationFingerprint,
            requestId: proposal.proposalId,
            continueRun: true,
          ),
        );
      },
      onTextOnly: () => unawaited(
        controller.pendingImageProposal != null
            ? controller.rejectPendingProposal(reason: '用户选择仅使用文字稿')
            : controller.discardActiveImageProposal(
                reason: '用户选择仅使用文字稿',
                continueRun: true,
              ),
      ),
      onSkip: () => unawaited(
        controller.pendingImageProposal != null
            ? controller.rejectPendingProposal(reason: '用户跳过本次生图')
            : controller.discardActiveImageProposal(
                reason: '用户跳过本次生图',
                continueRun: true,
              ),
      ),
      onCancel: controller.cancelActiveImageRequest,
      onReEdit: () => unawaited(controller.updateActiveImageProposal()),
      onRegenerate: () => unawaited(controller.updateActiveImageProposal()),
      onAbandon: () => unawaited(
        controller.discardActiveImageProposal(
          reason: '用户放弃本次生图',
          continueRun: true,
        ),
      ),
      onRetryDownload: () =>
          unawaited(controller.retryActiveImageDownload(continueRun: false)),
      onDiscard: () => unawaited(
        controller.discardActiveImageProposal(
          reason: '用户放弃生成图',
          continueRun: true,
        ),
      ),
      onApplyToBeat: (image) {
        final proposal = controller.activeImageProposal;
        if (proposal == null) return;
        final index = controller.lastGeneratedImages.indexWhere(
          (item) => item.sha256 == image.sha256,
        );
        if (index < 0) return;
        unawaited(
          controller.adoptGeneratedImage(
            proposalId: proposal.proposalId,
            imageIndex: index,
            continueRun: true,
          ),
        );
      },
      onMattingApplied: (image, result) =>
          unawaited(controller.applyMattingToActiveImage(image, result)),
    );
  }

  AgentAttachmentUsageActions get attachmentUsageActions {
    final controller = _controller;
    if (controller == null) return const AgentAttachmentUsageActions();
    return AgentAttachmentUsageActions(
      onAccept: () => unawaited(controller.acceptAttachmentUsageProposal()),
      onReject: () => unawaited(controller.rejectAttachmentUsageProposal()),
    );
  }

  // ---------------------------------------------------------------------------
  // 附件草案
  // ---------------------------------------------------------------------------

  Future<void> addAttachments() async {
    if (_draftAttachments.length >= maxAgentAttachmentsPerMessage) {
      _setNotice(
        '单条消息最多 $maxAgentAttachmentsPerMessage 个附件，请先发送或移除部分附件',
        isError: true,
      );
      return;
    }
    try {
      final picked = await _attachmentPicker(
        maxCount: maxAgentAttachmentsPerMessage,
      );
      final room = maxAgentAttachmentsPerMessage - _draftAttachments.length;
      final acceptedItems = room <= 0
          ? const <PickedAgentAttachment>[]
          : picked.items.take(room).toList(growable: false);
      final overflow =
          picked.items.length - acceptedItems.length + picked.truncatedCount;
      final added = <AgentAttachmentDraft>[
        for (final item in acceptedItems) _draftFromPicked(item),
      ];
      _draftAttachments.addAll(added);
      final notes = <String>[];
      if (picked.rejectedReasons.isNotEmpty) {
        notes.add(picked.rejectedReasons.join('；'));
      }
      if (overflow > 0) {
        notes.add('超过单条消息上限 $maxAgentAttachmentsPerMessage 个，已忽略 $overflow 个');
      }
      if (notes.isNotEmpty) {
        _setNotice('附件部分未添加：${notes.join('；')}', isError: true);
      } else {
        notifyListeners();
      }
    } catch (error) {
      _setNotice('选择附件失败：$error', isError: true);
    }
  }

  AgentAttachmentDraft _draftFromPicked(PickedAgentAttachment item) {
    final usages = item.isAudio
        ? {AttachmentUsage.addToProject}
        : {AttachmentUsage.understandingReference};
    return AgentAttachmentDraft(
      id: 'att-${DateTime.now().microsecondsSinceEpoch}-${_draftSeq++}',
      fileName: item.name,
      sizeBytes: item.bytes.length,
      usages: usages,
      mimeType: item.mimeType,
      bytes: item.bytes,
      // 图片直接复用原始字节作为缩略图，避免额外的编解码开销。
      thumbnailBytes: item.isImage ? item.bytes : null,
    );
  }

  void removeAttachment(String id) {
    final before = _draftAttachments.length;
    _draftAttachments.removeWhere((item) => item.id == id);
    if (_draftAttachments.length != before) notifyListeners();
  }

  void updateAttachmentUsages(String id, Set<AttachmentUsage> usages) {
    final index = _draftAttachments.indexWhere((item) => item.id == id);
    if (index < 0) return;
    _draftAttachments[index] = _draftAttachments[index].copyWith(
      usages: usages,
    );
    notifyListeners();
  }

  List<UserMessageAttachmentInput> _toControllerAttachments(
    List<AgentAttachmentDraft> drafts,
  ) {
    return [
      for (final draft in drafts)
        UserMessageAttachmentInput(
          id: draft.id,
          name: draft.fileName,
          bytes: draft.bytes ?? Uint8List(0),
          mimeType:
              draft.mimeType ??
              inferAgentAttachmentMimeType(draft.fileName) ??
              'application/octet-stream',
          usages: draft.usages
              .map(
                (usage) => switch (usage) {
                  AttachmentUsage.understandingReference =>
                    UserAttachmentUsage.understand,
                  AttachmentUsage.imageReference =>
                    UserAttachmentUsage.imageReference,
                  AttachmentUsage.addToProject =>
                    UserAttachmentUsage.projectAsset,
                },
              )
              .toSet(),
          assetCategory: draft.assetCategory?.name,
          targetBeatHint: draft.targetBeatHint,
        ),
    ];
  }

  // ---------------------------------------------------------------------------
  // 动作
  // ---------------------------------------------------------------------------

  Future<void> sendMessage(
    String text,
    List<AgentAttachmentDraft> attachments,
  ) async {
    final controller = _controller;
    final workspace = _workspace;
    if (controller == null || workspace == null) {
      _setNotice('剧情助手尚未就绪，请稍后再试', isError: true);
      return;
    }
    if (!isChatConfigured) {
      _setNotice('尚未配置对话模型，请先在 AI 设置中填写服务地址与模型', isError: true);
      return;
    }
    if (!canManageConversations) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty && attachments.isEmpty) return;
    if (_canStartNewRun != null && !_canStartNewRun()) {
      final reason = _startRunBlockedReason?.call()?.trim();
      _setNotice(
        (reason != null && reason.isNotEmpty)
            ? reason
            : '同时运行的剧情助手已达上限，请等待或停止其他作品的助手后再试',
        isError: true,
      );
      return;
    }
    if (_activeWriterSession() == null) {
      final writer = workspace.currentWriter;
      if (writer != null && writer.ownerKind == EditorSessionOwnerKind.mcp) {
        await _onTakeOverFromMcp?.call();
        if (_disposed ||
            !identical(_controller, controller) ||
            !canManageConversations) {
          return;
        }
      }
      final currentWriter = workspace.currentWriter;
      if (currentWriter == null) {
        if (controller.session == null || !controller.session!.canWrite) {
          _attachWritableSession(workspace);
        }
      } else if (currentWriter.ownerKind !=
              EditorSessionOwnerKind.builtinAgent ||
          !currentWriter.permission.canWrite) {
        // MCP 或其接管留下的 manual 写租约在内置助手发送时平滑切回内置助手。
        try {
          final session = workspace.takeover(
            ownerKind: EditorSessionOwnerKind.builtinAgent,
            permission: const SessionPermission.readWrite(),
          );
          controller.attachSession(session);
        } on EditorToolError catch (error) {
          _lastErrorText = error.message;
          _setNotice(error.message, isError: true);
          return;
        }
      }
    }
    _lastErrorText = null;
    _onRunStarting?.call();
    if (_disposed ||
        !identical(_controller, controller) ||
        !canManageConversations) {
      return;
    }
    // 发送前先提交编辑器里未失焦的手改，避免模型基于旧画面规划修改。
    _preparingSend = true;
    notifyListeners();
    try {
      await _onBeforePatchApply?.call();
    } finally {
      _preparingSend = false;
      if (!_disposed) notifyListeners();
    }
    if (_disposed ||
        !identical(_controller, controller) ||
        !canManageConversations) {
      return;
    }
    final converted = _toControllerAttachments(attachments);
    final beforeCount = controller.messages.length;
    final future = controller.sendUserMessage(trimmed, attachments: converted);
    // 控制器同步校验通过后已写入用户消息，此时即可清空附件草案。
    if (controller.messages.length > beforeCount) {
      _draftAttachments.clear();
      notifyListeners();
    }
    await future;
  }

  void syncManualProject(EditorProject next) {
    if (_disposed) return;
    _manualSyncEpoch++;
    final bindingId = _bindingProjectId;
    if (bindingId != null) {
      if (next.id == bindingId) {
        _pendingManualProject = next;
      }
      return;
    }
    final workspace = _workspace;
    if (workspace == null || workspace.projectId != next.id) return;
    try {
      workspace.syncExternalProject(next, bumpRevision: true);
      _originalProject = next;
    } catch (_) {
      // 同步失败不影响手动编辑本身，下一次助手写入会重新对齐引用。
    }
  }

  Future<void> startNewConversation() async {
    if (!canManageConversations) return;
    _draftAttachments.clear();
    _highlightedBeatRefs.clear();
    _lastErrorText = null;
    final controller = _controller;
    if (controller != null) {
      try {
        await controller.startNewConversation();
      } catch (_) {
        // 新建失败时保留内存清理结果，不阻断用户继续操作。
      }
    }
    if (!_disposed) notifyListeners();
  }

  Future<bool> switchConversation(String conversationId) async {
    if (!canManageConversations) return false;
    final controller = _controller;
    if (controller == null) return false;
    var switched = false;
    try {
      switched = await controller.switchConversation(conversationId);
    } catch (_) {
      switched = false;
    }
    if (switched) {
      _draftAttachments.clear();
      _highlightedBeatRefs.clear();
      _lastErrorText = null;
    }
    if (!_disposed) notifyListeners();
    return switched;
  }

  Future<bool> renameConversation(
    String conversationId,
    String newTitle,
  ) async {
    if (!canManageConversations) return false;
    final controller = _controller;
    if (controller == null) return false;
    var renamed = false;
    try {
      renamed = await controller.renameConversation(conversationId, newTitle);
    } catch (_) {
      renamed = false;
    }
    if (!_disposed) notifyListeners();
    return renamed;
  }

  Future<void> deleteConversation(String conversationId) async {
    if (!canManageConversations) return;
    final controller = _controller;
    if (controller == null) return;
    final deletingActive = controller.activeConversationId == conversationId;
    try {
      await controller.deleteConversation(conversationId);
    } catch (_) {
      // 删除失败时不抛出未捕获异常，保留当前列表状态供重试。
      return;
    }
    if (deletingActive) {
      _draftAttachments.clear();
      _highlightedBeatRefs.clear();
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> clearAllConversations() async {
    if (!canManageConversations) return;
    final controller = _controller;
    if (controller != null) {
      try {
        await controller.clearAllConversations();
      } catch (_) {
        // 清空失败时保留后续提示，不阻断用户继续操作。
      }
    }
    _draftAttachments.clear();
    _highlightedBeatRefs.clear();
    _lastErrorText = null;
    if (!_disposed) notifyListeners();
  }

  Future<void> clearConversation() async {
    if (!canManageConversations) return;
    final controller = _controller;
    if (controller != null) {
      try {
        await controller.clearConversation();
      } catch (_) {
        // 清空失败时保留后续提示，不阻断用户继续操作。
      }
    }
    _draftAttachments.clear();
    _highlightedBeatRefs.clear();
    if (!_disposed) notifyListeners();
  }

  Future<void> restoreSessionStartSnapshot() async {
    final workspace = _workspace;
    if (workspace == null) {
      _setNotice('当前没有可恢复的会话快照', isError: true);
      return;
    }
    try {
      final snapshots = await workspace.listRollbackSnapshots();
      if (snapshots.isEmpty) {
        _hasRollbackSnapshot = false;
        _setNotice('暂无可恢复的会话快照', isError: true);
        return;
      }
      final restored = await workspace.loadRollbackSnapshot(snapshots.first);
      if (restored == null) {
        _setNotice('快照已损坏，无法恢复', isError: true);
        return;
      }
      workspace.syncExternalProject(restored, bumpRevision: true);
      _originalProject = restored;
      _highlightedBeatRefs.clear();
      _onSnapshotRestored?.call(restored);
      _setNotice('已恢复到会话开始前的快照，可继续撤回');
    } catch (_) {
      _setNotice('恢复会话快照失败，请稍后重试', isError: true);
    }
  }

  void requestUndoTurn() {
    final turnId = _controller?.lastTurnSummary?.turnId;
    if (turnId == null || turnId.isEmpty) {
      _setNotice('当前没有可撤回的 AI 修改', isError: true);
      return;
    }
    _onUndoTurnRequested?.call(turnId);
  }

  void locateChanges() {
    final summaryRefs = _controller?.lastTurnSummary?.affectedBeatRefs;
    final refs = (summaryRefs != null && summaryRefs.isNotEmpty)
        ? summaryRefs
        : _highlightedBeatRefs.toList(growable: false);
    if (refs.isEmpty) {
      _setNotice('当前没有可定位的修改');
      return;
    }
    _onLocateBeatRefs?.call(List<String>.from(refs));
  }

  void clearHighlights() {
    if (_highlightedBeatRefs.isEmpty) return;
    _highlightedBeatRefs.clear();
    if (!_disposed) notifyListeners();
  }

  void stop() {
    final controller = _controller;
    if (controller == null) return;
    controller.stop();
    _setNotice('已停止当前运行，可继续调整后重试');
  }

  Future<void> playWorkingCopy() async {
    final workspace = _workspace;
    if (workspace == null) return;
    await _onPlayWorkingCopy(workspace.project);
  }

  void compareBeforeAfter() {
    final original = _originalProject;
    final workspace = _workspace;
    if (original == null || workspace == null) return;
    _onCompareBeforeAfter(original, workspace.project);
  }

  void locateIssue() {
    final issues =
        _controller?.lastDelivery?.unresolvedIssues ?? const <String>[];
    _onLocateIssue(issues);
  }

  Future<void> mergeBackToOriginal() async {
    if (_busy) return;
    final workspace = _workspace;
    final session = _activeWriterSession();
    if (workspace == null || session == null) {
      _setNotice('当前没有可合并的工作副本写会话，请先继续对话或停止并接管', isError: true);
      return;
    }
    _busy = true;
    notifyListeners();
    try {
      final result = await workspace.mergeBackToOriginal(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
      );
      _lastErrorText = null;
      _originalProject = result.project;
      _setNotice('已合并回原作品：${result.project.title}（${result.snapshotName}）');
      _onProjectMerged(result.project);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
      _setNotice(error.message, isError: true);
    } catch (_) {
      const message = '合并失败，原作品未被修改';
      _lastErrorText = message;
      _setNotice(message, isError: true);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> saveAsNewProject() async {
    if (_busy) return;
    final workspace = _workspace;
    final original = _originalProject;
    final session = _activeWriterSession();
    if (workspace == null || original == null || session == null) {
      _setNotice('当前没有可另存的工作副本写会话', isError: true);
      return;
    }
    _busy = true;
    notifyListeners();
    try {
      final saved = await workspace.saveAsNewProject(
        sessionId: session.id,
        leaseToken: session.leaseToken!,
        title: '${original.title}（助手副本）',
      );
      _lastErrorText = null;
      _setNotice('已另存为新作品「${saved.title}」');
      _onProjectSavedAsNew(saved);
    } on EditorToolError catch (error) {
      _lastErrorText = error.message;
      _setNotice(error.message, isError: true);
    } catch (_) {
      const message = '另存为新作品失败，请稍后重试';
      _lastErrorText = message;
      _setNotice(message, isError: true);
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> discardCopy() async {
    final controller = _controller;
    final workspace = _workspace;
    final projectId = workspace?.projectId ?? _originalProject?.id;
    if (controller != null) {
      controller.stop();
    }
    if (projectId != null) {
      try {
        await _sessionStore.cleanupTempForProject(projectId);
      } catch (_) {}
    }
    _setNotice('已放弃工作副本，原作品未受影响');
  }

  void _setNotice(String message, {bool isError = false}) {
    _lastActionMessage = message;
    _lastActionIsError = isError;
    _onNotice(message, isError: isError);
    notifyListeners();
  }

  void clearLastActionMessage() {
    if (_lastActionMessage == null) return;
    _lastActionMessage = null;
    _lastActionIsError = false;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelBindTimeout();
    _bundleResources?.dispose();
    _bundleResources = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_onControllerChanged);
      try {
        controller.stop();
      } catch (_) {}
      controller.dispose();
    }
    super.dispose();
  }
}

class _ActivityDraft {
  _ActivityDraft(this.startIndex);

  final int startIndex;
  final List<AgentActivityStep> steps = <AgentActivityStep>[];
  final List<String> shortLabels = <String>[];
}

import 'dart:async';
import 'dart:io' show Directory;
import 'dart:typed_data' show Uint8List;
import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/scheduler.dart' show SchedulerPhase;
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey;
import 'package:file_selector/file_selector.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/app/cache/cache_job.dart';
import 'package:arknights_story_player/app/cache/cache_page.dart';
import 'package:arknights_story_player/app/character/character_archive_data.dart';
import 'package:arknights_story_player/app/character/character_archive_page.dart';
import 'package:arknights_story_player/app/character/character_detail_page.dart';
import 'package:arknights_story_player/app/character/character_replay.dart';
import 'package:arknights_story_player/app/collections/collections_page.dart';
import 'package:arknights_story_player/app/collections/collections_store.dart';
import 'package:arknights_story_player/app/comic/terra_comic_page.dart';
import 'package:arknights_story_player/app/comic/terra_progress_store.dart';
import 'package:arknights_story_player/app/comic/terra_repository.dart';
import 'package:arknights_story_player/app/export/export_job.dart';
import 'package:arknights_story_player/app/export/story_export_page.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_format.dart';
import 'package:arknights_story_player/app/lore_extra/lore_extra_search.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_data.dart';
import 'package:arknights_story_player/app/lore_extra/roguelike_archive_page.dart';
import 'package:arknights_story_player/app/media/media_audio_coordinator.dart';
import 'package:arknights_story_player/app/media/media_favorites_store.dart';
import 'package:arknights_story_player/app/music/msr_audio_controller.dart';
import 'package:arknights_story_player/app/music/msr_mini_player.dart';
import 'package:arknights_story_player/app/music/msr_music_page.dart';
import 'package:arknights_story_player/app/music/msr_now_playing_page.dart';
import 'package:arknights_story_player/app/music/msr_repository.dart';
import 'package:arknights_story_player/app/story_index/asset_bundle_reader.dart';
import 'package:arknights_story_player/app/story_index/app_lore_provider.dart';
import 'package:arknights_story_player/app/story_index/story_fulltext_panel.dart';
import 'package:arknights_story_player/app/story_index/story_index_format.dart';
import 'package:arknights_story_player/app/story_index/story_line_replay.dart';
import 'package:arknights_story_player/app/story_index/story_search_engine.dart';
import 'package:arknights_story_player/app/story_index/story_search_hub.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/update/app_update.dart';
import 'package:arknights_story_player/story_editor/platform/editor_platform.dart';
import 'package:arknights_story_player/story_editor/preview/editor_preview.dart';
import 'package:arknights_story_player/story_editor/project/editor_material_index.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';
import 'package:arknights_story_player/story_editor/story_editor_page.dart';
import 'package:arknights_story_player/story_editor/agent/agent_background_status_bar.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/editor_agent_session_manager.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp.dart';
import 'package:arknights_story_player/story_editor/shared/agent_session_store.dart';
import 'package:arknights_story_player/story_player/data/asset_package.dart';
import 'package:arknights_story_player/story_player/data/cache_control.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_export.dart';
import 'package:arknights_story_player/story_player/story_player.dart';

import 'activity_images.dart';
import 'settings_page.dart';

class StoryLauncher extends StatefulWidget {
  const StoryLauncher({
    super.key,
    this.repository,
    this.editorStorage,
    this.storyIndexLoader,
    this.onThemeChanged,
    this.updateClient,
    this.androidAbi,
    this.msrAudioBackend,
  });
  final StoryRepository? repository;
  final EditorStorage? editorStorage;
  final Future<StorySearchEngine> Function()? storyIndexLoader;
  final ValueChanged<bool>? onThemeChanged;
  final AppUpdateClient? updateClient;
  final String? androidAbi;
  final MsrAudioBackend? msrAudioBackend;

  @override
  State<StoryLauncher> createState() => _StoryLauncherState();
}

class _StoryLauncherState extends State<StoryLauncher> {
  late final AssetStore? _ownedAssets = widget.repository == null
      ? AssetStore()
      : null;
  late final StoryRepository _repository =
      widget.repository ?? StoryRepository(_ownedAssets!);
  late final CharacterRepository _characterRepository = CharacterRepository();
  late final RoguelikeRepository _roguelikeRepository = RoguelikeRepository();
  late final AppLoreProvider _loreProvider = AppLoreProvider(
    storyEngineLoader: _loadStorySearchEngine,
    characterRepository: _characterRepository,
    storyRepository: _repository,
    extraSearchEngineLoader: _loadLoreExtraSearchEngine,
    roguelikeRepository: _roguelikeRepository,
    msrRepository: _msrRepository,
    terraComicRepository: _terraRepository,
  );
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _categoryPageController = PageController();
  List<StoryGroup>? _groups;
  StoryGroup? _activeGroup;
  final Map<String, String> _activityCovers = {};

  Future<CharacterIndex>? _characterIndex;
  String? _indexError;
  String? _playError;
  StoryEntry? _opening;
  StoryEntry? _busyEntry;
  String _busyHeading = '正在准备演出';
  String _filter = '';
  StorySearchScope _searchScope = StorySearchScope.catalog;
  StorySearchScope _preferredScope = StorySearchScope.catalog;
  bool _showSuggestions = false;
  final List<String> _searchHistory = [];
  static const _maxSearchHistory = 10;
  StoryFulltextStatus _fulltextStatus = const StoryFulltextStatus();
  StorySearchEngine? _storySearchEngine;
  Future<StorySearchEngine>? _storySearchEngineFuture;
  LoreExtraSearchEngine? _loreExtraSearchEngine;
  Future<LoreExtraSearchEngine?>? _loreExtraSearchEngineFuture;
  bool _searchHubActivated = false;
  String? _fulltextPersonId;
  String? _fulltextPersonName;
  String? _speakerFilterOverride;
  int _speakerFilterEpoch = 0;
  int _category = 0;
  String _libraryChannel = 'stories';
  bool _roguelikeOpened = false;
  bool _comicOpened = false;
  bool _musicOpened = false;
  late final MediaFavoritesStore _mediaFavorites = MediaFavoritesStore(
    _repository.store,
  );
  late final TerraProgressStore _terraProgress = TerraProgressStore(
    _repository.store,
  );
  late final TerraComicRepository _terraRepository = TerraComicRepository(
    _repository.store,
  );
  late final MsrRepository _msrRepository = MsrRepository(_repository.store);
  late final MsrAudioController _msrAudioController = MsrAudioController(
    repository: _msrRepository,
    initialBackend: widget.msrAudioBackend,
  );
  int _comicPagesBytes = 0;
  static const _catalogPageSize = 10;
  final Map<int, int> _catalogPages = {};
  int _page = 0;
  bool _editorOpened = false;
  EditorProject? _editorIncoming;
  late final _editorStorage =
      widget.editorStorage ??
      EditorStorage(
        assetLimitProvider: () =>
            _repository.store.playbackSettings.editorAssetLimitBytes,
      );
  late final _aiSettingsRepository = AiSettingsRepository(
    store: _repository.store,
  );
  static const ChatModelAdapter _chatModelAdapter = DartanticChatModelAdapter();
  late final ImageGenService _imageGenService = ImageGenService(
    resolveOfficialAsset: _resolveOfficialAsset,
  );
  Future<MediaCatalog?>? _officialMediaCatalogFuture;
  late final _agentSessionStore = _LazyFileAgentSessionStore(
    directoryProvider: _editorStorage.directoryPath,
  );
  late final EditorAgentHostHandle _editorAgentHostHandle =
      EditorAgentHostHandle();
  late final EditorMcpHostController? _mcpHostController =
      _repository.store.isDesktop
      ? EditorMcpHostController(
          storage: _editorStorage,
          store: _repository.store,
          aiSettingsRepository: _aiSettingsRepository,
          agentSessionStore: _agentSessionStore,
          loreProvider: _loreProvider,
          materialIndexProvider: _ensureEditorMaterialIndex,
          catalogProvider: _ensureOfficialMediaCatalog,
          officialThumbnailLoader: _resolveOfficialAsset,
        )
      : null;
  int _openMcpSettingsNonce = 0;
  int _openAiSettingsNonce = 0;
  int _openUpdateNonce = 0;
  AppUpdate? _pendingAutoUpdate;
  AppUpdateAsset? _pendingAutoUpdateAsset;
  late final CollectionsStore _collections = CollectionsStore(
    _repository.store,
  );
  late final _backupConfigRepository = BackupConfigRepository(
    store: _repository.store,
  );
  late final _backupService = BackupService(
    store: _repository.store,
    editorStorage: _editorStorage,
    configRepository: _backupConfigRepository,
    collectionsStore: _collections,
    aiSettingsRepository: _aiSettingsRepository,
    appVersionProvider: () => _appVersion ?? '',
  );
  int _editorReloadRevision = 0;
  int _cacheReturnPage = 0;
  int _collectionsReturnPage = 0;
  bool _busy = false;
  int _done = 0, _total = 0;
  Set<String> _cached = {};
  final Map<String, CachedStory> _cachedDetails = {};
  bool _loadingCached = true;
  String? _cacheMessage;
  final Map<String, CacheJob> _cacheJobs = {};
  String? _activeDerivePath;
  StoryEntry? _readyDeriveEntry;
  ({StoryEntry entry, String message})? _deriveFailure;
  EditorMaterialIndex? _editorMaterialIndex;
  Future<EditorMaterialIndex?>? _editorMaterialIndexFuture;
  bool _networkPaused = false;
  bool _mobileApproved = false;
  bool _networkStopped = false;
  Future<bool>? _networkConfirmation;
  StreamSubscription<List<ConnectivityResult>>? _cacheNetworkSubscription;

  late final AppUpdateClient _updateClient =
      widget.updateClient ?? AppUpdateClient();
  bool get _ownsUpdateClient => widget.updateClient == null;
  String? _appVersion;
  bool _autoUpdateChecked = false;
  bool _manualUpdateInteracted = false;

  bool _isJobActive(CacheJob job) =>
      job.status == CacheJobStatus.waiting ||
      job.status == CacheJobStatus.downloading ||
      job.status == CacheJobStatus.paused;

  /// 队列中是否存在进行中的下载任务；期间可继续添加任务，也可播放已缓存剧情。
  bool get _hasActiveJobs => _cacheJobs.values.any(_isJobActive);

  /// 是否有导出任务正在读取缓存；期间禁止清空、迁移或删除缓存，
  /// 否则未读取的文件会在导出中途消失（离线时尤其致命）。
  bool get _hasActiveExports =>
      _exportJobs.values.any((job) => job.status == ExportJobStatus.running);

  /// 「已处理 X / Y 幕」的已处理数：队列里已到达终态的任务数。
  int get _cachedDone =>
      _cacheJobs.values.where((job) => !_isJobActive(job)).length;

  int get _cachedTotal => _cacheJobs.length;

  void _syncCacheJobs() {
    var available = _repository.store.concurrency;
    for (final job in _cacheJobs.values) {
      if (job.control.cancelled ||
          job.status == CacheJobStatus.completed ||
          job.status == CacheJobStatus.failed ||
          job.status == CacheJobStatus.cancelled) {
        continue;
      }
      final admitted = !_networkPaused && !job.control.paused && available > 0;
      if (admitted) available--;
      job.control.setScheduled(admitted);
      job.status = job.control.paused
          ? CacheJobStatus.paused
          : admitted && job.started
          ? CacheJobStatus.downloading
          : CacheJobStatus.waiting;
    }
  }

  bool _deletingCache = false;
  bool _movingDirectory = false;

  final Map<String, ExportJob> _exportJobs = {};
  String? _exportDirectory;

  int? _cacheBytes;
  String? _cacheLocation;
  int? _editorDraftBytes;
  String? _editorDraftLocation;
  static const _categories = ['全部', '主线篇章', '支线活动', '微型故事集', '玩法衍生篇', '其他档案'];
  static const _navigation = [
    (Icons.library_books_outlined, '剧情馆', '01'),
    (Icons.people_outline, '人物档案', '02'),
    (Icons.edit_note, '创作', '03'),
    (Icons.tune, '系统设置', '04'),
  ];

  @override
  void initState() {
    super.initState();
    _collections.addListener(_onCollectionsChanged);
    _editorAgentHostHandle.addListener(_onEditorAgentHostChanged);
    _msrAudioController.addListener(_onMsrPlayerChanged);
    _msrRepository.addListener(_onMsrPlayerChanged);
    _searchFocus.addListener(_onSearchFocusChanged);
    HardwareKeyboard.instance.addHandler(_handleHardwareKey);
    _initialize();
  }

  void _onCollectionsChanged() {
    if (mounted) setState(() {});
  }

  void _onEditorAgentHostChanged() {
    if (mounted) setState(() {});
  }

  void _onMsrPlayerChanged() {
    if (mounted) setState(() {});
  }

  bool _handleHardwareKey(KeyEvent event) {
    if (!mounted || event is! KeyDownEvent) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (!_busy && _page == 0 && _activeGroup == null) {
        if (_showSuggestions) {
          _dismissSuggestions();
          return true;
        }
        if (_isSearchResultActive) {
          _clearSearch();
          return true;
        }
      }
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyK &&
        HardwareKeyboard.instance.isControlPressed) {
      _focusSearchShortcut();
      return true;
    }
    return false;
  }

  bool get _isSearchResultActive =>
      _filter.trim().isNotEmpty ||
      (_fulltextPersonId != null && _fulltextPersonId!.isNotEmpty) ||
      (_speakerFilterOverride != null && _speakerFilterOverride!.isNotEmpty);

  void _onSearchFocusChanged() {
    if (!mounted) return;
    final focused = _searchFocus.hasFocus;
    if (focused) {
      unawaited(_ensureSearchEngineLoaded());
    }
    if (_showSuggestions == focused) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showSuggestions != _searchFocus.hasFocus) {
          setState(() => _showSuggestions = _searchFocus.hasFocus);
        }
      });
    } else {
      setState(() => _showSuggestions = focused);
    }
  }

  Future<StorySearchEngine> _loadStorySearchEngine() {
    if (_storySearchEngine != null) {
      return Future<StorySearchEngine>.value(_storySearchEngine!);
    }
    final loader =
        widget.storyIndexLoader ??
        () => StorySearchEngine.open(AssetBundleStoryIndexReader());
    final existing = _storySearchEngineFuture;
    if (existing != null) return existing;
    final future = loader().then((engine) {
      if (mounted) {
        setState(() => _storySearchEngine = engine);
      } else {
        _storySearchEngine = engine;
      }
      return engine;
    });
    _storySearchEngineFuture = future.catchError((Object error, StackTrace st) {
      _storySearchEngineFuture = null;
      Error.throwWithStackTrace(error, st);
    });
    return _storySearchEngineFuture!;
  }

  Future<LoreExtraSearchEngine?> _loadLoreExtraSearchEngine() {
    if (_loreExtraSearchEngine != null) {
      return Future<LoreExtraSearchEngine?>.value(_loreExtraSearchEngine);
    }
    final existing = _loreExtraSearchEngineFuture;
    if (existing != null) return existing;
    final future = LoreExtraSearchEngine.open()
        .then<LoreExtraSearchEngine?>((engine) {
          if (mounted) {
            setState(() => _loreExtraSearchEngine = engine);
          } else {
            _loreExtraSearchEngine = engine;
          }
          return engine;
        })
        .catchError((Object _) {
          _loreExtraSearchEngineFuture = null;
          return null;
        });
    _loreExtraSearchEngineFuture = future;
    return future;
  }

  Future<void> _openCharacterById(
    String personId, {
    CharacterDetailTab initialTab = CharacterDetailTab.profile,
    String? initialFormId,
    String? highlightModuleId,
    String? highlightVoiceId,
    String? highlightSkinId,
  }) async {
    try {
      final index = await _characterRepository.loadIndex();
      final person = index.people.where((p) => p.id == personId).firstOrNull;
      if (person == null || !mounted) return;
      await Navigator.of(context).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => CharacterDetailPage(
            person: person,
            index: index,
            repository: _characterRepository,
            store: _repository.store,
            collections: _collections,
            onReplay: _openCharacterReplay,
            onSearchAllLines: _openPersonFulltextSearch,
            initialTab: initialTab,
            initialFormId: initialFormId,
            highlightModuleId: highlightModuleId,
            highlightVoiceId: highlightVoiceId,
            highlightSkinId: highlightSkinId,
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '无法打开对应人物档案', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _openRoguelikeArchive({
    String? initialTopicId,
    RoguelikeArchiveTab initialTab = RoguelikeArchiveTab.relics,
    String? highlightEntryId,
  }) async {
    if (!mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => RoguelikeArchivePage(
          repository: _roguelikeRepository,
          store: _repository.store,
          collections: _collections,
          initialTopicId: initialTopicId,
          initialTab: initialTab,
          highlightEntryId: highlightEntryId,
          onOpenCharacter: (personId) => unawaited(_openCharacterById(personId)),
        ),
      ),
    );
  }

  void _openExtraSearchHit(LoreExtraHit hit) {
    final doc = hit.doc;
    switch (doc.source) {
      case LoreExtraSourceType.module:
        if (doc.personId.isNotEmpty) {
          unawaited(
            _openCharacterById(
              doc.personId,
              initialTab: CharacterDetailTab.modules,
              initialFormId: doc.formId.isEmpty ? null : doc.formId,
              highlightModuleId: doc.entryId,
            ),
          );
        }
      case LoreExtraSourceType.voice:
        if (doc.personId.isNotEmpty) {
          unawaited(
            _openCharacterById(
              doc.personId,
              initialTab: CharacterDetailTab.voices,
              initialFormId: doc.formId.isEmpty ? null : doc.formId,
              highlightVoiceId: doc.entryId,
            ),
          );
        }
      case LoreExtraSourceType.skin:
        if (doc.personId.isNotEmpty) {
          unawaited(
            _openCharacterById(
              doc.personId,
              initialTab: CharacterDetailTab.gallery,
              initialFormId: doc.formId.isEmpty ? null : doc.formId,
              highlightSkinId: doc.entryId,
            ),
          );
        }
      case LoreExtraSourceType.roguelike:
        final tab = switch (doc.subType) {
          'squad' => RoguelikeArchiveTab.squads,
          'ending' => RoguelikeArchiveTab.endings,
          _ => RoguelikeArchiveTab.relics,
        };
        unawaited(
          _openRoguelikeArchive(
            initialTopicId: doc.topicId.isEmpty ? null : doc.topicId,
            initialTab: tab,
            highlightEntryId: doc.entryId,
          ),
        );
    }
  }

  Future<void> _ensureSearchEngineLoaded() async {
    if (_storySearchEngine != null) return;
    try {
      await _loadStorySearchEngine();
    } catch (_) {
      // 联想浮层的说话人词典为增强能力，加载失败时静默降级，切到台词 scope 时再展示错误。
    }
  }

  void _recordSearchHistory(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    _searchHistory.remove(trimmed);
    _searchHistory.insert(0, trimmed);
    if (_searchHistory.length > _maxSearchHistory) {
      _searchHistory.removeRange(_maxSearchHistory, _searchHistory.length);
    }
  }

  void _dismissSuggestions() {
    if (_showSuggestions) {
      setState(() => _showSuggestions = false);
    }
    _searchFocus.unfocus();
  }

  void _clearSearch() {
    _search.clear();
    _searchFocus.unfocus();
    setState(() {
      _filter = '';
      _fulltextPersonId = null;
      _fulltextPersonName = null;
      _speakerFilterOverride = null;
      _speakerFilterEpoch++;
      _showSuggestions = false;
      _fulltextStatus = const StoryFulltextStatus();
    });
  }

  void _selectSearchQuery(String query) {
    final trimmed = query.trim();
    _search.value = TextEditingValue(
      text: trimmed,
      selection: TextSelection.collapsed(offset: trimmed.length),
    );
    _searchFocus.unfocus();
    setState(() {
      _filter = trimmed;
      _showSuggestions = false;
      _searchHubActivated = true;
      _recordSearchHistory(trimmed);
      if (_fulltextPersonId == null && _speakerFilterOverride == null) {
        _searchScope = _preferredScope;
      }
    });
  }

  void _selectSpeakerSuggestion(SpeakerEntry speaker) {
    _search.clear();
    _searchFocus.unfocus();
    setState(() {
      _filter = '';
      _showSuggestions = false;
      _searchHubActivated = true;
      _searchScope = StorySearchScope.lines;
      if (speaker.personId != null && speaker.personId!.isNotEmpty) {
        _fulltextPersonId = speaker.personId;
        _fulltextPersonName = speaker.rawName;
        _speakerFilterOverride = null;
        _speakerFilterEpoch++;
      } else {
        _fulltextPersonId = null;
        _fulltextPersonName = null;
        _speakerFilterOverride = speaker.rawName;
        _speakerFilterEpoch++;
      }
    });
  }

  void _focusSearchShortcut() {
    if (_busy) return;
    setState(() {
      _page = 0;
      _libraryChannel = 'stories';
      _activeGroup = null;
      _showSuggestions = true;
    });
    _searchFocus.requestFocus();
  }

  Future<void> _loadAppVersion() async {
    if (!_ownsUpdateClient && _updateClient.currentVersion != null) {
      if (mounted) {
        setState(() => _appVersion = _updateClient.currentVersion);
      }
      return;
    }
    try {
      final info = await PackageInfo.fromPlatform();
      _updateClient.currentVersion = info.version;
      if (mounted) setState(() => _appVersion = info.version);
    } catch (_) {
      if (mounted) setState(() => _appVersion = null);
    }
  }

  /// 用系统浏览器打开外部链接（项目主页、发布页与更新包下载）。
  Future<void> _openExternalLink(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        AkToast.show(context, '无法打开链接，请检查浏览器设置。', tone: AkToastTone.warning);
      }
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '无法打开链接：$error', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _initializeAi() async {
    try {
      await _aiSettingsRepository.loadSettings();
      await _mcpHostController?.initializeFromSettings();
    } catch (_) {
      // AI / MCP 初始化失败不阻塞应用首屏。
    }
  }

  Future<void> _initialize() async {
    final versionLoad = _loadAppVersion();
    await _repository.store.loadSettings();
    unawaited(_checkAutoUpdateOnLaunch(versionLoad));
    unawaited(_initializeAi());
    await _collections.load();
    unawaited(_mediaFavorites.load());
    unawaited(_terraProgress.load());
    unawaited(_msrRepository.loadOfflineManifest());
    _exportDirectory = await _repository.store.exportDirectory();
    if (mounted) {
      widget.onThemeChanged?.call(
        _repository.store.playbackSettings.lightTheme,
      );
    }
    unawaited(_refreshCacheInfo());
    unawaited(_refreshEditorDraftInfo());
    try {
      final details = await _repository.cachedStoryDetails();
      if (mounted) {
        setState(() {
          _cachedDetails.addAll({
            for (final item in details) item.entry.path: item,
          });
          _cached = _cachedDetails.keys.toSet();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _cacheMessage = '无法读取离线记录，请检查存储权限或空间。');
    } finally {
      if (mounted) setState(() => _loadingCached = false);
    }
    if (mounted) {
      List<StoryGroup> localGroups;
      try {
        localGroups = await _repository.loadLocalIndex();
      } catch (_) {
        localGroups = [];
      }
      if (!mounted) return;
      setState(() {
        if (localGroups.isNotEmpty) _groups = localGroups;
        _restoreCachedDetails(localGroups);
      });
      unawaited(
        _repository.restoreCachedMetadata(localGroups).catchError((_) {}),
      );
      unawaited(_loadIndex());
    }
  }

  void _restoreCachedDetails(List<StoryGroup> groups) {
    for (final group in groups) {
      for (final entry in group.entries) {
        final item = _cachedDetails[entry.path];
        if (item != null &&
            (item.entry.title == entry.path || item.groupName.isEmpty)) {
          _cachedDetails[entry.path] = CachedStory(
            entry,
            groupName: group.name,
            groupId: group.id,
            entryType: group.entryType,
          );
        }
      }
    }
  }

  List<StoryGroup> get _offlineGroups {
    if (_cached.isEmpty) return [];
    final paths = <String>{
      for (final group in _groups ?? const <StoryGroup>[])
        for (final entry in group.entries)
          if (_cached.contains(entry.path)) entry.path,
      ..._cachedDetails.keys,
    };
    final groups = <String, List<CachedStory>>{};
    for (final path in paths) {
      final item = _cachedDetails[path];
      if (item == null || !_cached.contains(path) || item.groupName.isEmpty) {
        continue;
      }
      groups
          .putIfAbsent(
            '${item.entryType}\u0000${item.groupId}\u0000${item.groupName}',
            () => [],
          )
          .add(item);
    }
    return [
      for (final items in groups.values)
        StoryGroup(
          items.first.groupName,
          items.map((item) => item.entry).toList(),
          id: items.first.groupId,
          entryType: items.first.entryType,
        ),
    ];
  }

  Future<void> _refreshCacheInfo() async {
    try {
      final size = await _repository.store.cacheSize();
      final comicBytes = await _terraRepository.comicPagesCacheBytes();
      final location = _repository.store.isDesktop
          ? await _repository.store.cacheLocation()
          : null;
      if (mounted) {
        setState(() {
          _cacheBytes = size;
          _comicPagesBytes = comicBytes;
          _cacheLocation = location;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _cacheBytes = null;
          _comicPagesBytes = 0;
          _cacheLocation = null;
        });
      }
    }
  }

  /// 剧情馆内按路径定位条目，供派生作品回跳原剧情。
  StoryEntry? _entryByPath(String path) {
    for (final group in _groups ?? const <StoryGroup>[]) {
      for (final entry in _entries(group)) {
        if (entry.path == path) return entry;
      }
    }
    return null;
  }

  void _openMcpSettings() {
    if (!mounted) return;
    setState(() {
      _openMcpSettingsNonce++;
      _page = 3;
    });
  }

  void _openAiSettings() {
    if (!mounted) return;
    setState(() {
      _openAiSettingsNonce++;
      _page = 3;
    });
  }

  Future<void> _checkAutoUpdateOnLaunch(Future<void> versionLoad) async {
    if (_autoUpdateChecked) return;
    _autoUpdateChecked = true;
    await versionLoad;
    if (!mounted ||
        !_repository.store.playbackSettings.autoCheckUpdate ||
        _manualUpdateInteracted) {
      return;
    }
    final current = _updateClient.currentVersion?.trim();
    if (current == null || current.isEmpty) return;
    final AppUpdate? update;
    try {
      update = await _updateClient.check();
    } catch (_) {
      // 启动自动检查失败（网络异常、限流等）时静默跳过，不打扰用户。
      return;
    }
    if (!mounted ||
        update == null ||
        _manualUpdateInteracted ||
        !_repository.store.playbackSettings.autoCheckUpdate) {
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) return;
    String? abi = widget.androidAbi;
    if (defaultTargetPlatform == TargetPlatform.android && abi == null) {
      abi = await detectAndroidAbi();
      if (!mounted ||
          _manualUpdateInteracted ||
          !_repository.store.playbackSettings.autoCheckUpdate ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
    }
    final preferredAsset = selectPreferredUpdateAsset(
      update,
      platform: defaultTargetPlatform,
      androidAbi: abi,
    );
    await _showAutoUpdateDialog(update, preferredAsset);
  }

  Future<void> _showAutoUpdateDialog(
    AppUpdate update,
    AppUpdateAsset? preferredAsset,
  ) async {
    final c = AkControlTheme.colorsOf(context);
    final inApp =
        defaultTargetPlatform == TargetPlatform.android ||
        _repository.store.isDesktop;
    final actionLabel = preferredAsset == null
        ? '前往发布页'
        : (inApp ? '立即更新' : '前往下载');
    final currentVersion = _appVersion ?? _updateClient.currentVersion;
    final subtitle = currentVersion == null || currentVersion.trim().isEmpty
        ? update.version
        : '${currentVersion.startsWith('v') ? currentVersion : 'v$currentVersion'} → ${update.version}';
    final notes = update.notes.trim();
    var dontRemindAgain = false;

    final result = await showAkDialog<(bool, bool)?>(
      context: context,
      barrierDismissible: true,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AkDialog(
          size: AkDialogSize.sm,
          title: '发现新版本',
          subtitle: subtitle,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (notes.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      notes,
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        color: c.fgSecondary,
                        height: 1.6,
                      ),
                    ),
                  ),
                )
              else
                const Text('检测到新的可用版本，是否立即下载更新？'),
              if (preferredAsset != null) ...[
                const SizedBox(height: 10),
                Text(
                  preferredAsset.bytes == null
                      ? preferredAsset.name
                      : '${preferredAsset.name} · ${(preferredAsset.bytes! / 1048576).toStringAsFixed(1)} MB',
                  style: AkTypography.tacticalCode.copyWith(
                    fontSize: AkTypography.overline,
                    color: c.fgMuted,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              AkListItem.checkboxTile(
                key: const ValueKey('auto-update-dont-remind'),
                padding: EdgeInsets.zero,
                value: dontRemindAgain,
                title: '不再提醒',
                onChanged: (value) =>
                    setDialogState(() => dontRemindAgain = value ?? false),
              ),
            ],
          ),
          actions: [
            AkButton(
              key: const ValueKey('auto-update-cancel'),
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () =>
                  Navigator.pop(dialogContext, (false, dontRemindAgain)),
              label: '取消',
            ),
            AkButton(
              key: const ValueKey('auto-update-confirm'),
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () =>
                  Navigator.pop(dialogContext, (true, dontRemindAgain)),
              label: actionLabel,
            ),
          ],
        ),
      ),
    );

    if (!mounted || result == null) return;
    final (confirmed, dontRemind) = result;
    if (!confirmed) {
      if (dontRemind) {
        await _changePlaybackSettings(
          _repository.store.playbackSettings.copyWith(autoCheckUpdate: false),
        );
      }
      return;
    }
    if (preferredAsset == null) {
      unawaited(_openExternalLink(update.pageUri));
      return;
    }
    if (!inApp) {
      unawaited(_openExternalLink(preferredAsset.uri));
      return;
    }
    setState(() {
      _pendingAutoUpdate = update;
      _pendingAutoUpdateAsset = preferredAsset;
      _openUpdateNonce++;
      _page = 3;
    });
  }

  void _openEditorSourceStory(String path) {
    final entry = _entryByPath(path);
    if (entry == null) {
      AkToast.show(context, '剧情馆里没有找到这部原剧情', tone: AkToastTone.warning);
      return;
    }
    unawaited(_open(entry));
  }

  Future<void> _playEditorProject(EditorProject project) async {
    MediaAudioCoordinator.instance.notifyExternalAudioStarted();
    EditorAudioFiles? audioFiles;
    try {
      final prepared = await prepareEditorPlayback(project, _repository.store);
      audioFiles = prepared.audioFiles;
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => StoryPlayer(
            story: prepared.story,
            settings: _repository.store.playbackSettings,
            resumable: null,
            onProgress: null,
          ),
        ),
      );
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '作品播放失败，请检查脚本后重试', tone: AkToastTone.danger);
      }
    } finally {
      await audioFiles?.dispose();
    }
  }

  Future<void> _refreshEditorDraftInfo() async {
    try {
      final size = await _editorStorage.storageBytes();
      final location = _repository.store.isDesktop
          ? await _editorStorage.directoryPath()
          : null;
      if (mounted) {
        setState(() {
          _editorDraftBytes = size;
          _editorDraftLocation = location;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _editorDraftBytes = null;
          _editorDraftLocation = null;
        });
      }
    }
  }

  Future<void> _openEditorDraftDirectory() async {
    try {
      await _editorStorage.openDirectory();
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '无法打开草稿目录：$error', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _openCacheDirectory() async {
    try {
      await _repository.store.openCacheDirectory();
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '无法打开缓存目录：$error', tone: AkToastTone.danger);
      }
    }
  }

  /// Windows 上缓存路径含非 ASCII 字符时 just_audio_windows 打不开本地音频，
  /// 所以切换目录前先把这类路径拦下来。
  bool _pathBreaksAudio(String path) =>
      defaultTargetPlatform == TargetPlatform.windows &&
      path.runes.any((rune) => rune > 0x7f);

  Future<void> _moveCacheDirectory() async {
    if (_busy ||
        _hasActiveJobs ||
        _hasActiveExports ||
        _deletingCache ||
        _movingDirectory) {
      return;
    }
    setState(() => _movingDirectory = true);
    try {
      final path = await getDirectoryPath(confirmButtonText: '选择缓存目录');
      if (path == null || !mounted) return;
      if (_hasActiveExports) {
        AkToast.show(
          context,
          '有素材导出任务进行中，请等待完成后再切换缓存目录。',
          tone: AkToastTone.warning,
        );
        return;
      }
      if (_pathBreaksAudio(path)) {
        AkToast.show(
          context,
          '所选路径包含中文，Windows 上会导致音频无法播放，请改用纯英文路径。',
          tone: AkToastTone.warning,
        );
        return;
      }
      await _repository.store.moveCacheDirectory(path);
      await _refreshCacheInfo();
      if (mounted) {
        AkToast.show(context, '缓存目录已切换，原目录文件仍然保留。', tone: AkToastTone.success);
      }
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '无法切换缓存目录：$error', tone: AkToastTone.danger);
      }
    } finally {
      if (mounted) setState(() => _movingDirectory = false);
    }
  }

  Future<void> _changeConcurrency(int value) async {
    setState(() => _repository.store.concurrency = value);
    _syncCacheJobs();
    try {
      await _repository.store.setConcurrency(value);
    } catch (_) {
      if (mounted) {
        AkToast.show(
          context,
          '并发设置无法保存，当前值仅在本次运行中生效。',
          tone: AkToastTone.warning,
        );
      }
    }
  }

  Future<void> _changeMobileDataPrompt(bool enabled) async {
    // setMobileDataApproved 同步更新字段，先重建让开关状态立即生效。
    setState(() {});
    try {
      await _repository.store.setMobileDataApproved(!enabled);
    } catch (_) {
      if (mounted) {
        AkToast.show(
          context,
          '提示设置无法保存，当前选择仅在本次运行中生效。',
          tone: AkToastTone.warning,
        );
      }
    }
  }

  void _handleBackupRestored(RestoreResult result) {
    if (result.restoredSettings) {
      widget.onThemeChanged?.call(
        _repository.store.playbackSettings.lightTheme,
      );
    }
    final creationsChanged =
        result.addedProjects > 0 ||
        result.updatedProjects > 0 ||
        result.conflictCopies > 0 ||
        result.deletedProjects > 0;
    if (creationsChanged) {
      unawaited(_editorAgentHostHandle.requestStopAll());
      _mcpHostController?.handleExternalProjectsReloaded();
      _editorReloadRevision++;
    }
    if (mounted) {
      setState(() {});
    }
    unawaited(_refreshEditorDraftInfo());
  }

  Future<void> _changePlaybackSettings(PlaybackSettings value) async {
    try {
      final write = _repository.store.setPlaybackSettings(value);
      widget.onThemeChanged?.call(value.lightTheme);
      setState(() {});
      await write;
    } catch (_) {
      if (mounted) {
        AkToast.show(
          context,
          '设置无法保存，当前值仅在本次运行中生效。',
          tone: AkToastTone.warning,
        );
      }
    }
  }

  Future<bool> _checkCacheNetwork([
    List<ConnectivityResult>? connections,
  ]) async {
    if (_networkStopped) return false;
    if (!_repository.store.isMobile ||
        _mobileApproved ||
        _repository.store.mobileDataApproved) {
      return true;
    }
    if (connections == null) {
      try {
        connections = await _repository.store.cacheConnections();
      } catch (_) {
        connections = [];
      }
    }
    if (!connections.contains(ConnectivityResult.mobile) &&
        (connections.contains(ConnectivityResult.wifi) ||
            connections.contains(ConnectivityResult.ethernet))) {
      return true;
    }
    if (_networkConfirmation != null) return _networkConfirmation!;
    if (!mounted) return false;
    setState(() {
      _networkPaused = true;
      _syncCacheJobs();
    });
    var dontAskAgain = false;
    final confirmation =
        showAkDialog<(bool, bool)?>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => StatefulBuilder(
            builder: (dialogContext, setDialogState) => AkDialog(
              size: AkDialogSize.sm,
              showCloseButton: false,
              title: '使用移动数据缓存？',
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('当前网络可能使用移动数据。剧情图片和音频可能消耗较多流量，是否继续本次缓存？'),
                  const SizedBox(height: 10),
                  AkListItem.checkboxTile(
                    key: const ValueKey('mobile-data-dont-ask'),
                    padding: EdgeInsets.zero,
                    value: dontAskAgain,
                    title: '不再提示',
                    onChanged: (value) =>
                        setDialogState(() => dontAskAgain = value ?? false),
                  ),
                ],
              ),
              actions: [
                AkButton(
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: () =>
                      Navigator.pop(dialogContext, (false, dontAskAgain)),
                  label: '停止缓存',
                ),
                AkButton(
                  variant: AkButtonVariant.primary,
                  size: AkControlSize.sm,
                  onPressed: () =>
                      Navigator.pop(dialogContext, (true, dontAskAgain)),
                  label: '继续缓存',
                ),
              ],
            ),
          ),
        ).then((result) {
          // 只有批准继续时才按勾选持久化偏好；拒绝不持久化，下次仍会询问。
          if (result?.$1 == true && result?.$2 == true) {
            unawaited(
              _repository.store.setMobileDataApproved(true).catchError((_) {}),
            );
          }
          return result?.$1 == true;
        });
    _networkConfirmation = confirmation;
    try {
      final allowed = await confirmation;
      _mobileApproved = allowed;
      _networkStopped = !allowed;
      if (mounted) {
        setState(() {
          _networkPaused = false;
          if (!allowed) {
            for (final job in _cacheJobs.values) {
              if (job.status == CacheJobStatus.waiting ||
                  job.status == CacheJobStatus.downloading ||
                  job.status == CacheJobStatus.paused) {
                job.control.cancel();
                job.status = CacheJobStatus.cancelled;
              }
            }
          }
          _syncCacheJobs();
        });
      }
      return allowed;
    } finally {
      _networkConfirmation = null;
    }
  }

  void _retryCacheJob(CacheJob job) => _cacheEntry(
    job.entry,
    deriveOnComplete: job.deriveOnComplete,
    autoOpenOnDerive: job.autoOpenOnDerive,
  );

  Future<void> _cacheGroup(StoryGroup group) async {
    if (_busy || _deletingCache || _movingDirectory) return;
    final entries = group.entries;
    if (entries.isEmpty) return;

    bool isExporting(StoryEntry entry) {
      final exportJob = _exportJobs[entry.path];
      return exportJob != null && exportJob.status == ExportJobStatus.running;
    }

    final alreadyCached = <StoryEntry>[];
    final activeInQueue = <StoryEntry>[];
    final exportingNow = <StoryEntry>[];
    final toQueue = <StoryEntry>[];
    for (final entry in entries) {
      if (_cached.contains(entry.path)) {
        alreadyCached.add(entry);
      } else if (_cacheJobs[entry.path] case final existing?
          when _isJobActive(existing)) {
        activeInQueue.add(entry);
      } else if (isExporting(entry)) {
        exportingNow.add(entry);
      } else {
        toQueue.add(entry);
      }
    }

    if (toQueue.isEmpty) {
      if (!mounted) return;
      final message = activeInQueue.isNotEmpty
          ? '「${group.name}」的剩余剧情已在缓存队列中。'
          : exportingNow.isNotEmpty
          ? '「${group.name}」部分剧情正在导出素材，请等待完成后再缓存。'
          : '「${group.name}」已全部缓存。';
      AkToast.show(context, message, tone: AkToastTone.info);
      return;
    }

    if (toQueue.length >= 5) {
      final skippedParts = <String>[
        if (alreadyCached.isNotEmpty) '跳过已缓存 ${alreadyCached.length} 幕',
        if (activeInQueue.isNotEmpty) '队列中 ${activeInQueue.length} 幕',
        if (exportingNow.isNotEmpty) '跳过导出中 ${exportingNow.length} 幕',
      ];
      final detail = skippedParts.isEmpty
          ? '将把「${group.name}」的 ${toQueue.length} 幕剧情依次加入离线缓存队列。'
          : '将把「${group.name}」的 ${toQueue.length} 幕剧情依次加入离线缓存队列（${skippedParts.join('，')}）。';
      final confirmed = await showAkDialog<bool>(
        context: context,
        builder: (dialogContext) => AkDialog(
          size: AkDialogSize.sm,
          title: '缓存整章剧情？',
          content: Text('$detail\n可在「离线与缓存」页随时暂停或取消。'),
          actions: [
            AkButton(
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialogContext, false),
              label: '取消',
            ),
            AkButton(
              variant: AkButtonVariant.primary,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialogContext, true),
              label: '开始缓存（${toQueue.length} 幕）',
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    if (!_hasActiveJobs) {
      _mobileApproved = false;
      _networkStopped = false;
    }
    final allowed = await _checkCacheNetwork();
    if (!allowed) {
      if (mounted && _networkStopped) {
        setState(() => _cacheMessage = '已停止缓存，未继续使用移动数据。');
      }
      return;
    }
    if (!mounted) return;

    final jobs = <CacheJob>[];
    for (final entry in toQueue) {
      if (_cached.contains(entry.path)) continue;
      final existing = _cacheJobs[entry.path];
      if (existing != null && _isJobActive(existing)) continue;
      if (isExporting(entry)) continue;
      final job = CacheJob(entry);
      _cacheJobs[entry.path] = job;
      jobs.add(job);
    }
    if (jobs.isEmpty) return;

    setState(() {
      _cacheMessage = null;
      _syncCacheJobs();
    });
    _ensureCacheNetworkSubscription();
    for (final job in jobs) {
      unawaited(_runJob(job));
    }
    AkToast.show(
      context,
      '已将「${group.name}」${jobs.length} 幕加入缓存队列',
      tone: AkToastTone.success,
    );
  }

  /// 把一段剧情加入下载队列并立即开始执行；已有任务在下载时同样可以继续添加。
  /// 完成与否由每个任务自行上报，全部结束后在 [_checkCacheSettled] 收尾。
  Future<void> _cacheEntry(
    StoryEntry entry, {
    bool deriveOnComplete = false,
    bool autoOpenOnDerive = false,
  }) async {
    if (_busy || _deletingCache || _movingDirectory) return;
    if (_cached.contains(entry.path)) return;
    final existing = _cacheJobs[entry.path];
    if (existing != null && _isJobActive(existing)) {
      if (deriveOnComplete) {
        setState(() {
          existing.deriveOnComplete = true;
          if (autoOpenOnDerive) existing.autoOpenOnDerive = true;
          _activeDerivePath = entry.path;
          _deriveFailure = null;
        });
      }
      return;
    }
    if (!_hasActiveJobs) {
      // 新一轮下载会话：移动数据批准与停止状态重新确认。
      _mobileApproved = false;
      _networkStopped = false;
    }
    final allowed = await _checkCacheNetwork();
    if (!allowed) {
      if (mounted && _networkStopped) {
        setState(() => _cacheMessage = '已停止缓存，未继续使用移动数据。');
      }
      return;
    }
    if (!mounted) return;
    final job = CacheJob(
      entry,
      deriveOnComplete: deriveOnComplete,
      autoOpenOnDerive: autoOpenOnDerive,
    );
    setState(() {
      _cacheJobs[entry.path] = job;
      _cacheMessage = null;
      if (deriveOnComplete) {
        _activeDerivePath = entry.path;
        _readyDeriveEntry = null;
        _deriveFailure = null;
      }
      _syncCacheJobs();
    });
    _ensureCacheNetworkSubscription();
    unawaited(_runJob(job));
  }

  void _ensureCacheNetworkSubscription() {
    if (!_repository.store.isMobile || _cacheNetworkSubscription != null) {
      return;
    }
    _cacheNetworkSubscription = _repository.store.cacheConnectionChanges.listen(
      (connections) {
        if (!_hasActiveJobs && _networkConfirmation == null) return;
        unawaited(_checkCacheNetwork(connections));
      },
      onError: (Object _) {
        if (!_hasActiveJobs && _networkConfirmation == null) return;
        unawaited(_checkCacheNetwork([]));
      },
    );
  }

  Future<void> _runJob(CacheJob job) async {
    try {
      await job.control.checkpoint();
      job.started = true;
      final group = (_groups ?? const <StoryGroup>[])
          .where(
            (group) =>
                group.entries.any((entry) => entry.path == job.entry.path),
          )
          .firstOrNull;
      job.status = CacheJobStatus.downloading;
      if (mounted) setState(() {});
      final errors = await _repository.cacheEntry(
        job.entry,
        group: group,
        control: job.control,
        onProgress: (done, total) {
          job.done = done;
          job.total = total;
          if (mounted) setState(() {});
        },
      );
      await job.control.checkpoint();
      if (errors.isEmpty) {
        job.status = CacheJobStatus.completed;
        _recordCachedStory(job.entry, group);
        if (job.deriveOnComplete && mounted) {
          _onDeriveCacheCompleted(job);
        }
      } else {
        job.status = CacheJobStatus.failed;
        job.error = job.deriveOnComplete
            ? _describeDeriveErrors(errors)
            : errors.join('；');
        if (job.deriveOnComplete && mounted) {
          setState(() {
            _deriveFailure = (entry: job.entry, message: job.error!);
          });
        }
      }
    } on CacheCancelled {
      job.status = CacheJobStatus.cancelled;
      if (job.started) {
        try {
          await _repository.forgetCachedStory(job.entry);
        } catch (error) {
          job.error = '无法删除离线记录：$error';
          job.status = CacheJobStatus.failed;
        }
      }
      if (_activeDerivePath == job.entry.path) {
        _activeDerivePath = null;
      }
    } catch (error) {
      job.status = CacheJobStatus.failed;
      job.error = job.deriveOnComplete ? _describeDeriveError(error) : '$error';
      if (job.deriveOnComplete && mounted) {
        setState(() {
          _deriveFailure = (entry: job.entry, message: job.error!);
        });
      }
    } finally {
      _syncCacheJobs();
      if (mounted) setState(() {});
      _checkCacheSettled();
    }
  }

  void _recordCachedStory(StoryEntry entry, StoryGroup? group) {
    _cached.add(entry.path);
    _cachedDetails[entry.path] = CachedStory(
      entry,
      groupName: group?.name ?? '',
      groupId: group?.id ?? '',
      entryType: group?.entryType ?? 'NONE',
    );
  }

  /// 队列里不再有进行中的任务时统一收尾：断开网络监听并汇总提示。
  /// 用户中途删除任务或重试失败任务都会改变队列，因此每次任务结束都要重新检查。
  void _checkCacheSettled() {
    if (_hasActiveJobs) return;
    final subscription = _cacheNetworkSubscription;
    _cacheNetworkSubscription = null;
    // 取消监听立即生效，界面收尾不等待平台释放订阅。
    unawaited(subscription?.cancel());
    _repository.store.releaseMemory();
    unawaited(_refreshCacheInfo());
    unawaited(_refreshEditorDraftInfo());
    if (!mounted) return;
    final stopped = _networkStopped;
    final completed = _cacheJobs.values
        .where((job) => job.status == CacheJobStatus.completed)
        .length;
    final failures = _cacheJobs.values
        .where((job) => job.status == CacheJobStatus.failed)
        .toList();
    setState(() {
      _networkPaused = false;
      _cacheMessage = [
        if (stopped) '已停止缓存，未继续使用移动数据。',
        if (_cacheJobs.isNotEmpty) '缓存完成，共 $completed 幕。',
        if (failures.isNotEmpty)
          '部分剧情缓存失败：\n${failures.map((job) => '${job.entry.title}：${job.error}').join('\n')}',
      ].join('\n');
    });
  }

  void _toggleCacheJob(CacheJob job) {
    setState(() {
      if (job.control.paused) {
        job.control.resume();
      } else {
        job.control.pause();
      }
      _syncCacheJobs();
    });
  }

  void _toggleCacheJobDerive(CacheJob job) {
    setState(() {
      if (job.deriveOnComplete && job.autoOpenOnDerive) {
        job.autoOpenOnDerive = false;
      } else {
        job.deriveOnComplete = true;
        job.autoOpenOnDerive = true;
      }
    });
  }

  void _removeCacheJob(CacheJob job) {
    setState(() {
      job.control.cancel();
      job.status = CacheJobStatus.cancelled;
      _cacheJobs.remove(job.entry.path);
      if (_activeDerivePath == job.entry.path) {
        _activeDerivePath = null;
      }
      if (_deriveFailure?.entry.path == job.entry.path) {
        _deriveFailure = null;
      }
      _syncCacheJobs();
    });
    _checkCacheSettled();
  }

  void _toggleAllCacheJobs() {
    final active = _cacheJobs.values.where(_isJobActive).toList();
    if (active.isEmpty) return;
    final allPaused = active.every((job) => job.control.paused);
    setState(() {
      for (final job in active) {
        if (allPaused) {
          job.control.resume();
        } else {
          job.control.pause();
        }
      }
      _syncCacheJobs();
    });
  }

  Future<void> _cancelAllCacheJobs() async {
    final pending = _cacheJobs.values
        .where(
          (job) =>
              job.status != CacheJobStatus.completed &&
              job.status != CacheJobStatus.cancelled &&
              !_cached.contains(job.entry.path),
        )
        .toList();
    if (pending.isEmpty) return;
    final activeCount = pending.where(_isJobActive).length;
    if (activeCount >= 2) {
      final confirmed = await showAkDialog<bool>(
        context: context,
        builder: (dialogContext) => AkDialog(
          size: AkDialogSize.sm,
          title: '取消全部缓存任务？',
          content: Text('将停止并移除当前 $activeCount 项正在进行或等待中的缓存任务。已完整缓存的剧情不受影响。'),
          actions: [
            AkButton(
              variant: AkButtonVariant.ghost,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialogContext, false),
              label: '继续缓存',
            ),
            AkButton(
              variant: AkButtonVariant.danger,
              size: AkControlSize.sm,
              onPressed: () => Navigator.pop(dialogContext, true),
              label: '取消全部',
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      for (final job in pending) {
        job.control.cancel();
        job.status = CacheJobStatus.cancelled;
        _cacheJobs.remove(job.entry.path);
      }
      _syncCacheJobs();
    });
    _checkCacheSettled();
  }

  // ---------- 素材导出 ----------

  StoryGroup? _lookupGroup(String path) => (_groups ?? const <StoryGroup>[])
      .where((group) => group.entries.any((entry) => entry.path == path))
      .firstOrNull;

  Future<String> _defaultExportDirectory() async {
    // Android 导出为 zip 并走系统分享，没有目录概念，无需拼接默认路径。
    if (!_repository.store.isDesktop) return '';
    try {
      final base =
          await getDownloadsDirectory() ??
          await getApplicationDocumentsDirectory();
      final separator = defaultTargetPlatform == TargetPlatform.windows
          ? r'\'
          : '/';
      return '${base.path}$separator方舟档案室';
    } catch (_) {
      return '';
    }
  }

  /// 打开素材导出对话框；已有任务时直接挂接到同一任务查看进度或结果。
  Future<void> _openExportDialog(StoryEntry entry) async {
    if (!_repository.store.supportsExport) return;
    final parentPath = _exportDirectory ?? await _defaultExportDirectory();
    if (!mounted) return;
    await showAkDialog<void>(
      context: context,
      builder: (context) => StoryExportDialog(
        repository: _repository,
        entry: entry,
        group: _lookupGroup(entry.path),
        parentPath: parentPath,
        cached: _cached.contains(entry.path),
        appVersion: _appVersion,
        existingJob: _exportJobs[entry.path],
        onStartExport: _startExport,
      ),
    );
    if (!mounted) return;
    // 终态任务随对话框关闭移除；运行中的任务保留供后台继续。
    final job = _exportJobs[entry.path];
    if (job != null && job.status != ExportJobStatus.running) {
      setState(() => _exportJobs.remove(entry.path));
    }
  }

  ExportJob _startExport(
    AssetPackage package,
    List<AssetItem> items,
    String parentPath,
  ) {
    final job = ExportJob(
      package: package,
      items: items,
      parentPath: parentPath,
    );
    _exportJobs[package.storyPath] = job;
    _exportDirectory = parentPath;
    // 目录记忆是桌面偏好；Android 的 zip 后端不使用 parentPath，不持久化。
    if (_repository.store.isDesktop) {
      unawaited(_repository.store.setExportDirectory(parentPath));
    }
    // 立即重建，让设置页/缓存页的缓存维护按钮反映「导出中」。
    setState(() {});
    unawaited(_runExportJob(job));
    return job;
  }

  Future<void> _runExportJob(ExportJob job) async {
    final store = _repository.store;
    try {
      await store.runCacheDownload(
        () async {
          final result = await StoryExporter(store).export(
            target: job.target,
            package: job.package,
            items: job.items,
            parentPath: job.parentPath,
            appVersion: _appVersion,
            control: job.control,
            onProgress: (done, total, bytes) =>
                job.apply(done: done, total: total, bytes: bytes),
          );
          job.apply(status: ExportJobStatus.completed, result: result);
        },
        control: job.control,
        story: job.package.storyPath,
      );
      if (job.status == ExportJobStatus.completed) _notifyExportFinished(job);
    } on CacheCancelled {
      try {
        await job.target.deleteDirectory();
      } catch (_) {}
      job.apply(status: ExportJobStatus.cancelled);
    } catch (error) {
      job.apply(status: ExportJobStatus.failed, error: '$error');
    } finally {
      // 终态解除缓存维护禁用；菜单文字由任务监听器自行刷新。
      if (mounted) setState(() {});
    }
  }

  void _notifyExportFinished(ExportJob job) {
    if (!mounted) return;
    final result = job.result;
    if (result == null) return;
    final hasFailure = result.failures.isNotEmpty;
    AkToast.show(
      context,
      hasFailure
          ? '素材导出完成，${result.failures.length} 个文件失败，详见 manifest.json。'
          : job.target.describeCompletion(result.rootPath),
      tone: hasFailure ? AkToastTone.warning : AkToastTone.success,
      duration: const Duration(seconds: 6),
      actionLabel: job.target.openActionLabel,
      onAction: () async {
        try {
          await job.target.openResult();
        } catch (_) {}
      },
    );
  }

  Future<void> _deleteCached(List<StoryEntry> entries) async {
    if (_busy || _deletingCache || _movingDirectory || _hasActiveExports) {
      return;
    }
    final confirm = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkDialog(
        size: AkDialogSize.sm,
        title: '删除离线剧情？',
        content: Text('删除选中的 ${entries.length} 幕剧情的离线记录和全部缓存素材。'),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(context, false),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            stripes: true,
            onPressed: () => Navigator.pop(context, true),
            label: '删除',
          ),
        ],
      ),
    );
    if (confirm != true ||
        !mounted ||
        _busy ||
        _deletingCache ||
        _movingDirectory ||
        _hasActiveExports) {
      return;
    }
    setState(() => _deletingCache = true);
    try {
      for (final entry in entries) {
        await _repository.deleteCachedStory(entry);
        _cacheJobs.remove(entry.path);
      }
      final cached = await _repository.cachedStories();
      if (!mounted) return;
      setState(() {
        _cached.removeAll(entries.map((entry) => entry.path));
        _cached.addAll(cached);
      });
    } catch (error) {
      if (mounted) {
        AkToast.show(
          context,
          '删除未完全完成：$error',
          tone: AkToastTone.danger,
          actionLabel: '重试',
          onAction: () => _deleteCached(entries),
        );
      }
      try {
        final cached = await _repository.cachedStories();
        if (mounted) {
          setState(() {
            for (final entry in entries) {
              if (!cached.contains(entry.path)) _cached.remove(entry.path);
            }
            _cached.addAll(cached);
          });
        }
      } catch (_) {}
    } finally {
      if (mounted) setState(() => _deletingCache = false);
      await _refreshCacheInfo();
    }
  }

  Future<void> _clearCache() async {
    if (_hasActiveJobs ||
        _hasActiveExports ||
        _busy ||
        _deletingCache ||
        _movingDirectory) {
      return;
    }
    final confirm = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkDialog(
        size: AkDialogSize.sm,
        accentColor: AkControlTheme.colorsOf(context).danger,
        title: '清空素材缓存？',
        content: const Text(
          '删除所有已下载的剧情脚本、图片和音频，并清除离线记录。保留剧情目录和下载设置，之后播放需要重新下载。',
        ),
        actions: [
          AkButton(
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: () => Navigator.pop(context, false),
            label: '取消',
          ),
          AkButton(
            variant: AkButtonVariant.danger,
            size: AkControlSize.sm,
            stripes: true,
            onPressed: () => Navigator.pop(context, true),
            label: '清空缓存',
          ),
        ],
      ),
    );
    if (confirm != true ||
        !mounted ||
        _hasActiveJobs ||
        _hasActiveExports ||
        _busy ||
        _deletingCache ||
        _movingDirectory) {
      return;
    }
    setState(() => _deletingCache = true);
    try {
      await _repository.clearCache();
      await _msrRepository.loadOfflineManifest(reload: true);
      _cacheJobs.clear();
      if (mounted) {
        setState(() => _cacheMessage = null);
        AkToast.show(context, '素材缓存已清空。', tone: AkToastTone.success);
      }
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '清理未完全完成：$error', tone: AkToastTone.danger);
      }
    } finally {
      try {
        final cached = await _repository.cachedStories();
        if (mounted) setState(() => _cached = cached);
      } catch (_) {
        if (mounted) {
          AkToast.show(
            context,
            '无法刷新离线记录，请重新打开应用确认。',
            tone: AkToastTone.warning,
          );
        }
      } finally {
        if (mounted) setState(() => _deletingCache = false);
        await _refreshCacheInfo();
      }
    }
  }

  Future<void> _loadGroupCovers(List<StoryGroup> groups) async {
    for (final group in groups) {
      final mappedCover = activityImages[group.id];
      if (mappedCover != null) _activityCovers[group.id] = mappedCover;
    }
    if (mounted) setState(() {});

    try {
      _characterIndex ??= _characterRepository.loadIndex();
      final characters = await _characterIndex;
      if (characters == null) return;
      for (final group in groups) {
        if (!group.id.startsWith('story_')) continue;
        final setIndex = group.id.lastIndexOf('_set_');
        if (setIndex <= 6) continue;
        final code = group.id.substring(6, setIndex);
        final character = characters.people
            .where((person) => person.id.endsWith('_$code'))
            .firstOrNull;
        if (character != null) {
          _activityCovers[group.id] = character.portraitUrl;
        }
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  Future<void> _loadIndex() async {
    setState(() => _indexError = null);
    try {
      final groups = await _repository.refreshIndex();
      if (!mounted) return;
      setState(() {
        _groups = groups;
        _restoreCachedDetails(groups);
      });
      unawaited(_loadGroupCovers(groups));
      unawaited(_repository.restoreCachedMetadata(groups).catchError((_) {}));
      unawaited(_refreshCacheInfo());
      unawaited(_refreshEditorDraftInfo());
    } catch (e) {
      if (mounted) setState(() => _indexError = '剧情目录加载失败：$e');
    }
  }

  Future<void> _openCharacterReplay(
    CharacterStory story,
    CharacterSnippet snippet,
  ) => _open(
    StoryEntry(story.title, story.path),
    archiveStory: story,
    snippet: snippet,
  );

  Future<void> _openLineReplay(StoryLineReplayTarget target) {
    if (_filter.trim().isNotEmpty) {
      _recordSearchHistory(_filter);
    }
    return _open(
      StoryEntry(target.storyTitle, target.storyPath),
      lineReplay: target,
    );
  }

  void _openPersonFulltextSearch(CharacterSummary person) {
    _search.clear();
    _searchFocus.unfocus();
    setState(() {
      _filter = '';
      _activeGroup = null;
      _fulltextPersonId = person.id;
      _fulltextPersonName = person.name;
      _speakerFilterOverride = null;
      _speakerFilterEpoch++;
      _searchScope = StorySearchScope.lines;
      _searchHubActivated = true;
      _showSuggestions = false;
      _page = 0;
      _libraryChannel = 'stories';
    });
  }

  String _describeDeriveError(Object error) {
    if (error is FormatException) {
      final msg = error.message.toString().trim();
      return msg.isEmpty ? '脚本解析失败，无法派生此剧情' : '脚本解析失败：$msg';
    }
    final typeName = error.runtimeType.toString().toLowerCase();
    final text = error.toString();
    final lower = text.toLowerCase();
    if (error is TimeoutException ||
        typeName.contains('socketexception') ||
        typeName.contains('httpexception') ||
        typeName.contains('handshakeexception') ||
        typeName.contains('clientexception') ||
        lower.contains('socketexception') ||
        lower.contains('httpexception') ||
        lower.contains('timeout') ||
        lower.contains('connection') ||
        lower.contains('network') ||
        lower.contains('网络')) {
      return '网络异常：无法下载剧情资源，请检查连接后重试';
    }
    if (typeName.contains('filesystemexception') ||
        typeName.contains('pathaccessexception') ||
        typeName.contains('pathnotfoundexception') ||
        lower.contains('filesystemexception') ||
        lower.contains('no space') ||
        lower.contains('enospc') ||
        lower.contains('permission denied') ||
        lower.contains('disk') ||
        lower.contains('磁盘') ||
        lower.contains('写入失败')) {
      return '磁盘写入异常：请检查存储空间或目录权限后重试';
    }
    if (lower.contains('format') ||
        lower.contains('parse') ||
        lower.contains('解析')) {
      return '脚本解析失败：$text';
    }
    return '派生失败：$text';
  }

  String _describeDeriveErrors(List<String> errors) {
    final joined = errors.join('；');
    final lower = joined.toLowerCase();
    if (lower.contains('socketexception') ||
        lower.contains('http') ||
        lower.contains('timeout') ||
        lower.contains('connection') ||
        lower.contains('network') ||
        lower.contains('网络')) {
      return '网络异常：$joined';
    }
    if (lower.contains('filesystemexception') ||
        lower.contains('no space') ||
        lower.contains('enospc') ||
        lower.contains('permission denied') ||
        lower.contains('disk') ||
        lower.contains('磁盘') ||
        lower.contains('写入失败')) {
      return '磁盘写入异常：$joined';
    }
    if (lower.contains('formatexception') ||
        lower.contains('解析') ||
        lower.contains('脚本')) {
      return '脚本解析失败：$joined';
    }
    return '派生缓存失败：$joined';
  }

  Future<EditorMaterialIndex?> _ensureEditorMaterialIndex() {
    if (_editorMaterialIndex != null) {
      return Future.value(_editorMaterialIndex);
    }
    return _editorMaterialIndexFuture ??= EditorMaterialRepository()
        .load()
        .then<EditorMaterialIndex?>((index) {
          _editorMaterialIndex = index;
          return index;
        })
        .catchError((Object _) {
          // 瞬时加载失败后清空缓存 Future，允许下次派生重试。
          _editorMaterialIndexFuture = null;
          return null;
        });
  }

  Future<MediaCatalog?> _ensureOfficialMediaCatalog() {
    return _officialMediaCatalogFuture ??=
        MediaCatalog.load(
          _repository.store,
          transient: true,
        ).then<MediaCatalog?>((catalog) => catalog).catchError((Object _) {
          // 网络或缓存瞬时失败时清空缓存，避免后续参考图解析永久失效。
          _officialMediaCatalogFuture = null;
          return null;
        });
  }

  /// 为生图参考图按受控官方键拉取图片字节（复用本地缓存与瞬态拉取，不写死外部地址）。
  Future<Uint8List?> _resolveOfficialAsset(String refId) async {
    final trimmed = refId.trim();
    if (trimmed.isEmpty) return null;
    final catalog = await _ensureOfficialMediaCatalog();
    if (catalog == null) return null;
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
      try {
        final bytes = await _repository.store.loadTransient(uri);
        if (bytes.isNotEmpty && detectImageMimeType(bytes) != null) {
          return bytes;
        }
      } catch (_) {
        // 单个候选类别 404 或瞬时失败时继续尝试下一候选，最终由生图服务统一返回 REFERENCE_FETCH_FAILED。
      }
    }
    return null;
  }

  void _onDeriveCacheCompleted(CacheJob job) {
    if (job.autoOpenOnDerive) {
      unawaited(_openDerivedProject(job.entry));
      return;
    }
    setState(() {
      _deriveFailure = null;
      _readyDeriveEntry = job.entry;
      if (_activeDerivePath == job.entry.path) {
        _activeDerivePath = null;
      }
    });
  }

  Future<void> _openDerivedProject(StoryEntry entry) async {
    try {
      final document = await _repository.loadEntry(entry);
      // 仅当脚本含背景/CG 视觉键时才等待素材索引解析中文幕名，纯文本脚本无需阻塞读取大索引。
      final needsVisualLabels = document.script.commands.any(
        (c) =>
            (c.tag == 'background' || c.tag == 'image') &&
            c.value('image').trim().isNotEmpty,
      );
      final materialIndex = needsVisualLabels
          ? await _ensureEditorMaterialIndex()
          : _editorMaterialIndex;
      if (!mounted) return;
      final derived = EditorProject.fromScript(
        entry.title,
        document.script,
        splitMode: ScriptSplitMode.paragraph,
        materialIndex: materialIndex,
      ).copyWith(derivedFrom: entry.path);
      if (!mounted) return;
      setState(() {
        _readyDeriveEntry = null;
        _deriveFailure = null;
        if (_activeDerivePath == entry.path) {
          _activeDerivePath = null;
        }
        _editorIncoming = derived;
        _editorOpened = true;
        _page = 4;
      });
    } catch (error) {
      if (!mounted) return;
      final message = _describeDeriveError(error);
      setState(() {
        _readyDeriveEntry = null;
        if (_activeDerivePath == entry.path) {
          _activeDerivePath = null;
        }
        _deriveFailure = (entry: entry, message: message);
      });
      AkToast.show(
        context,
        message,
        tone: AkToastTone.danger,
        actionLabel: '重试',
        onAction: () => unawaited(_deriveEntry(entry)),
      );
    }
  }

  Future<void> _deriveEntry(StoryEntry entry) async {
    if (_busy || _deletingCache || _movingDirectory) return;
    unawaited(_ensureEditorMaterialIndex());
    if (_cached.contains(entry.path)) {
      await _openDerivedProject(entry);
      return;
    }
    final activeJob = _cacheJobs[entry.path];
    if (activeJob != null && _isJobActive(activeJob)) {
      final percent = activeJob.total == 0
          ? 0
          : ((activeJob.done / activeJob.total) * 100).round().clamp(0, 100);
      var autoOpen = activeJob.autoOpenOnDerive;
      final confirmed = await showAkDialog<bool>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AkDialog(
            size: AkDialogSize.sm,
            title: '正在缓存此剧情',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('该剧情正在缓存（已完成 $percent%），完成后可派生'),
                const SizedBox(height: 10),
                AkListItem.checkboxTile(
                  key: const ValueKey('derive-auto-open-checkbox'),
                  padding: EdgeInsets.zero,
                  value: autoOpen,
                  title: '完成后自动打开派生',
                  onChanged: (value) =>
                      setDialogState(() => autoOpen = value ?? false),
                ),
              ],
            ),
            actions: [
              AkButton(
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialogContext, false),
                label: '取消',
              ),
              AkButton(
                variant: AkButtonVariant.primary,
                size: AkControlSize.sm,
                onPressed: () => Navigator.pop(dialogContext, true),
                label: '确定',
              ),
            ],
          ),
        ),
      );
      if (confirmed == true && mounted) {
        setState(() {
          activeJob.deriveOnComplete = true;
          activeJob.autoOpenOnDerive = autoOpen;
          _activeDerivePath = entry.path;
          _deriveFailure = null;
        });
      }
      return;
    }
    await _cacheEntry(entry, deriveOnComplete: true);
  }

  Widget? _buildAgentBackgroundStatusBar({required bool bottomSafeArea}) {
    final tasks = _editorAgentHostHandle.tasks;
    if (tasks.isEmpty) return null;
    return AgentBackgroundStatusBar(
      items: agentBackgroundBarItems(tasks),
      bottomSafeArea: bottomSafeArea,
      onReturnToProject: (projectId) {
        setState(() {
          _page = 4;
          _editorOpened = true;
        });
        _editorAgentHostHandle.requestOpenProject(projectId);
      },
      onStopProject: (projectId) {
        unawaited(_editorAgentHostHandle.requestStopProject(projectId));
      },
      onDismissItem: _editorAgentHostHandle.requestDismissNotice,
    );
  }

  Widget? _buildDeriveStatusBar({required bool bottomSafeArea}) {
    Widget wrap(Widget bar) => bottomSafeArea
        ? SafeArea(top: false, left: false, right: false, child: bar)
        : bar;
    final c = AkControlTheme.colorsOf(context);
    final activePath = _activeDerivePath;
    final activeJob = activePath != null ? _cacheJobs[activePath] : null;
    if (activeJob != null && _isJobActive(activeJob)) {
      final ratio = activeJob.total == 0
          ? null
          : (activeJob.done / activeJob.total).clamp(0.0, 1.0);
      final percent = ratio == null ? null : (ratio * 100).round();
      final detail = activeJob.status == CacheJobStatus.paused
          ? '已暂停，等待恢复'
          : activeJob.total == 0
          ? '正在后台缓存，完成后可打开编辑…'
          : '正在后台缓存 ${activeJob.done} / ${activeJob.total}（$percent%）';
      return wrap(
        Container(
          key: const Key('derive-status-bar'),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(
              top: BorderSide(color: c.borderStrong),
              left: BorderSide(color: c.accent, width: AkSpacing.barW),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const AkSpinner(size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '派生《${activeJob.entry.title}》',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            fontWeight: FontWeight.w600,
                            color: c.fg,
                          ),
                        ),
                        Text(
                          detail,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: AkTypography.xs,
                            color: c.fgMuted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  AkButton(
                    key: const Key('derive-open-queue-btn'),
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    onPressed: _openCache,
                    label: '队列',
                  ),
                  const SizedBox(width: 4),
                  AkButton(
                    key: const Key('derive-cancel-btn'),
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.xs,
                    onPressed: () => _removeCacheJob(activeJob),
                    label: '取消',
                  ),
                ],
              ),
              const SizedBox(height: 6),
              AkProgress(value: ratio, semanticsLabel: '派生缓存进度'),
            ],
          ),
        ),
      );
    }

    final failure = _deriveFailure;
    if (failure != null) {
      return wrap(
        Container(
          key: const Key('derive-status-bar'),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(
              top: BorderSide(color: c.borderStrong),
              left: BorderSide(color: c.danger, width: AkSpacing.barW),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Icon(Icons.error_outline, size: 16, color: c.danger),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '《${failure.entry.title}》${failure.message}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: AkTypography.sm, color: c.danger),
                ),
              ),
              const SizedBox(width: 8),
              AkButton(
                key: const Key('derive-retry-btn'),
                variant: AkButtonVariant.outline,
                size: AkControlSize.xs,
                onPressed: () => unawaited(_deriveEntry(failure.entry)),
                label: '重试',
              ),
              const SizedBox(width: 4),
              AkIconButton(
                size: AkControlSize.xs,
                tooltip: '关闭派生提示',
                onPressed: () => setState(() => _deriveFailure = null),
                icon: Icons.close,
              ),
            ],
          ),
        ),
      );
    }

    final ready = _readyDeriveEntry;
    if (ready != null) {
      return wrap(
        Container(
          key: const Key('derive-status-bar'),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border(
              top: BorderSide(color: c.borderStrong),
              left: BorderSide(color: c.success, width: AkSpacing.barW),
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Row(
            children: [
              Icon(Icons.check_circle_outline, size: 16, color: c.success),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '《${ready.title}》已就绪',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: AkTypography.sm,
                    fontWeight: FontWeight.w600,
                    color: c.fg,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              AkButton(
                key: const Key('derive-open-ready-btn'),
                variant: AkButtonVariant.primary,
                size: AkControlSize.xs,
                onPressed: () => unawaited(_openDerivedProject(ready)),
                label: '立即打开编辑',
              ),
              const SizedBox(width: 4),
              AkIconButton(
                size: AkControlSize.xs,
                tooltip: '关闭就绪提示',
                onPressed: () => setState(() => _readyDeriveEntry = null),
                icon: Icons.close,
              ),
            ],
          ),
        ),
      );
    }
    return null;
  }

  Future<void> _openScriptReader(
    StoryEntry entry, {
    int? initialCommandIndex,
  }) async {
    if (_busy || _deletingCache || _movingDirectory) return;
    setState(() {
      _busy = true;
      _busyHeading = '正在读取剧本';
      _busyEntry = entry;
      _playError = null;
      _opening = entry;
      _done = 0;
      _total = 0;
    });
    _repository.store.playbackScope = _cached.contains(entry.path)
        ? entry.path
        : null;
    ScriptJumpTarget? pendingTheaterJump;
    try {
      final document = await _repository.loadEntry(entry);
      if (!document.script.commands.any(
        (c) => c.tag == 'dialogue' || c.text.isNotEmpty,
      )) {
        throw const FormatException('脚本中没有可阅读内容');
      }
      final prepared = await _repository.prepareForReader(document);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyEntry = null;
        _done = 0;
        _total = 0;
      });
      final matchedGroup = _lookupGroup(entry.path);
      pendingTheaterJump = await Navigator.of(context).push<ScriptJumpTarget?>(
        MaterialPageRoute<ScriptJumpTarget?>(
          builder: (_) => ScriptReaderPage(
            story: prepared,
            settings: _repository.store.playbackSettings,
            onSettingsChanged: _changePlaybackSettings,
            initialCommandIndex: initialCommandIndex,
            collections: _collections,
            chapterName: matchedGroup?.name ?? '',
            storyTitle: entry.title,
            storyPath: entry.path,
            scriptHash: document.sourceHash,
          ),
        ),
      );
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        setState(() => _playError = '加载失败：$e');
        if (_page == 2) {
          AkToast.show(context, '加载失败：$e', tone: AkToastTone.danger);
        }
      }
    } finally {
      _repository.store.playbackScope = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _busyEntry = null;
          _done = 0;
          _total = 0;
        });
      }
      unawaited(_refreshCacheInfo());
      unawaited(_refreshEditorDraftInfo());
    }
    if (pendingTheaterJump != null && mounted) {
      await _open(
        entry,
        mode: StoryOpenMode.theater,
        initialJump: pendingTheaterJump,
      );
    }
  }

  Future<void> _open(
    StoryEntry entry, {
    CharacterStory? archiveStory,
    CharacterSnippet? snippet,
    StoryLineReplayTarget? lineReplay,
    StoryOpenMode? mode,
    ScriptJumpTarget? initialJump,
  }) async {
    final archive =
        (archiveStory != null && snippet != null) || lineReplay != null;
    if (!archive &&
        initialJump == null &&
        (mode ?? _repository.store.playbackSettings.storyOpenMode) ==
            StoryOpenMode.script) {
      await _openScriptReader(entry);
      return;
    }
    if (_busy || _deletingCache || _movingDirectory) return;
    // 下载任务在后台继续执行，播放已缓存剧情不再被缓存中拦截。
    setState(() {
      _busy = true;
      _busyHeading = '正在准备演出';
      _busyEntry = entry;
      _playError = null;
      _opening = entry;
      _done = 0;
      _total = 0;
    });
    // 已缓存剧情播放期间的动态补下素材归入它的独立目录；
    // 在线试看则进共享层，不产生无法管理的临时目录。
    _repository.store.playbackScope = _cached.contains(entry.path)
        ? entry.path
        : null;
    try {
      final document = await _repository.loadEntry(entry);
      if (!document.script.commands.any(
        (c) => c.tag == 'dialogue' || c.text.isNotEmpty,
      )) {
        throw const FormatException('脚本中没有可播放内容');
      }
      final location = lineReplay != null
          ? locateStoryLineReplay(document, lineReplay)
          : (archiveStory != null && snippet != null)
          ? locateCharacterReplay(document, archiveStory, snippet)
          : null;
      final scriptHash = PlaybackProgress.fingerprint(document.script);
      // 有保存进度时作为可选恢复点传入播放器，是否失效由「从上次继续」点击时校验。
      final saved = _repository.store.getPlaybackProgress(entry.path);
      final prepared = await _repository.prepare(
        document,
        onProgress: (done, total) {
          if (mounted) {
            setState(() {
              _done = done;
              _total = total;
            });
          }
        },
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _busyEntry = null;
        _done = 0;
        _total = 0;
      });
      final matchedGroup = _lookupGroup(entry.path);
      MediaAudioCoordinator.instance.notifyExternalAudioStarted();
      Future<void> progressWrite = Future.value();
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => StoryPlayer(
            story: prepared,
            settings: _repository.store.playbackSettings,
            onSettingsChanged: _changePlaybackSettings,
            resumable: archive || initialJump != null ? null : saved,
            archiveMode: archive,
            initialCommandIndex:
                location?.commandIndex ?? initialJump?.commandIndex,
            initialChoiceOverrides: initialJump?.choiceOverrides ?? const {},
            archiveNotice: location?.notice,
            collections: _collections,
            chapterName: matchedGroup?.name ?? '',
            storyTitle: entry.title,
            storyPath: entry.path,
            scriptHash: document.sourceHash,
            onProgress: (position) {
              progressWrite = progressWrite.catchError((_) {}).then((_) async {
                if (position == null) {
                  await _repository.store.markStoryCompleted(entry.path);
                  await _repository.store.removePlaybackProgress(entry.path);
                } else {
                  await _repository.store.setPlaybackProgress(
                    PlaybackProgress(
                      path: entry.path,
                      scriptHash: scriptHash,
                      checkpoint: position,
                    ),
                  );
                }
              });
              return progressWrite;
            },
          ),
        ),
      );
      await progressWrite.catchError((_) {});
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) {
        setState(() => _playError = '加载失败：$e');
        if (_page == 2 || archive) {
          AkToast.show(context, '加载失败：$e', tone: AkToastTone.danger);
        }
      }
    } finally {
      _repository.store.playbackScope = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _busyEntry = null;
          _done = 0;
          _total = 0;
        });
      }
      unawaited(_refreshCacheInfo());
      unawaited(_refreshEditorDraftInfo());
    }
  }

  int _categoryOf(StoryGroup group) => switch (group.entryType) {
    'MAINLINE' => 1,
    'ACTIVITY' => 2,
    'MINI_ACTIVITY' => 3,
    'GAMEPLAY' => 4,
    _ => 5,
  };

  List<StoryEntry> _entries(StoryGroup group) {
    final query = _filter.trim().toLowerCase();
    if (query.isEmpty || group.name.toLowerCase().contains(query)) {
      return group.entries;
    }
    return group.entries
        .where((entry) => entry.title.toLowerCase().contains(query))
        .toList();
  }

  List<StoryGroup> _browseGroups(int category) =>
      (_groups ?? const <StoryGroup>[])
          .where((group) => category == 0 || _categoryOf(group) == category)
          .toList();

  List<StoryGroup> _searchCatalogGroups() {
    if (_filter.trim().isEmpty) return const <StoryGroup>[];
    return (_groups ?? const <StoryGroup>[])
        .where((group) => _entries(group).isNotEmpty)
        .toList();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final c = AkControlTheme.colorsOf(context);
      final desktop = constraints.maxWidth >= AkSizing.desktopBreakpoint;
      final navigationPage = _page == 2
          ? _cacheReturnPage
          : _page == 5
          ? _collectionsReturnPage
          : _page;
      final selectedNavIndex = navigationPage == 4
          ? 2
          : navigationPage == 3
          ? 3
          : navigationPage;
      final glassNavigation =
          !desktop &&
          _repository.store.isMobile &&
          !MediaQuery.highContrastOf(context);
      final deriveBar = _buildDeriveStatusBar(bottomSafeArea: glassNavigation);
      final agentBar = _buildAgentBackgroundStatusBar(
        bottomSafeArea: glassNavigation && deriveBar == null,
      );
      final showMsrMiniPlayer = _msrAudioController.hasTrack;
      final hasBottomOverlayBar =
          deriveBar != null || agentBar != null || showMsrMiniPlayer;
      final navDestinations = [
        for (var i = 0; i < _navigation.length; i++)
          AkNavDestination(
            icon: _navigation[i].$1,
            label: _navigation[i].$2,
            code: _navigation[i].$3,
            badgeCount: i == 2 ? _editorAgentHostHandle.navBadgeCount : 0,
            subItems: i == 0
                ? const [
                    AkNavSubItem(
                      key: Key('side-sub-stories'),
                      id: 'stories',
                      label: '剧情目录',
                      icon: Icons.menu_book_outlined,
                    ),
                    AkNavSubItem(
                      key: Key('side-sub-roguelike'),
                      id: 'roguelike',
                      label: '集成战略',
                      icon: Icons.explore_outlined,
                    ),
                    AkNavSubItem(
                      key: Key('side-sub-comic'),
                      id: 'comic',
                      label: '泰拉记事社',
                      icon: Icons.auto_stories_outlined,
                    ),
                    AkNavSubItem(
                      key: Key('side-sub-music'),
                      id: 'music',
                      label: '塞壬唱片',
                      icon: Icons.album_outlined,
                    ),
                  ]
                : const [],
          ),
      ];
      final navigationBar = AkBottomNav(
        destinations: navDestinations,
        selectedIndex: selectedNavIndex,
        onSelected: _selectDestination,
        backgroundColor: glassNavigation
            ? c.bgSurface.withValues(alpha: 0.86)
            : null,
      );
      final canPopLibrary =
          _page != 0 ||
          (_libraryChannel == 'stories' &&
              _activeGroup == null &&
              !_showSuggestions &&
              !_isSearchResultActive);
      return PopScope(
        canPop: !_busy && canPopLibrary,
        onPopInvokedWithResult: (didPop, result) {
          if (didPop || _busy || _page != 0) return;
          if (_libraryChannel != 'stories') {
            _selectLibraryChannel('stories');
          } else if (_activeGroup != null) {
            _leaveActivity();
          } else if (_showSuggestions) {
            _dismissSuggestions();
          } else if (_isSearchResultActive) {
            _clearSearch();
          }
        },
        child: Scaffold(
          extendBody: glassNavigation,
          body: SafeArea(
            bottom: !glassNavigation,
            child: Stack(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (desktop) _sidebar(navDestinations, selectedNavIndex),
                    Expanded(
                      child: Column(
                        children: [
                          Expanded(
                            child: Builder(
                              builder: (innerContext) =>
                                  MediaQuery.removePadding(
                                    context: innerContext,
                                    removeBottom:
                                        glassNavigation && hasBottomOverlayBar,
                                    child: AkPageTransition(
                                      transitionKey: _page,
                                      child: IndexedStack(
                                        index: _page,
                                        children: [
                                          _library(),
                                          CharacterArchivePage(
                                            store: _repository.store,
                                            collections: _collections,
                                            onOpenCollections: _openCollections,
                                            active: _page == 1,
                                            onReplay: _openCharacterReplay,
                                            onSearchAllLines: _openPersonFulltextSearch,
                                            onBrowse: () => setState(() {
                                              _page = 0;
                                              _libraryChannel = 'stories';
                                            }),
                                          ),
                                          CachePage(
                                            groups: _offlineGroups,
                                            loading: _loadingCached,
                                            active: _page == 2,
                                            onBack: () => setState(
                                              () => _page = _cacheReturnPage,
                                            ),
                                            cached: [
                                              for (final item in _cachedDetails.values)
                                                if (_cached.contains(item.entry.path))
                                                  item.entry,
                                            ],
                                            caching: _hasActiveJobs,
                                            progressPaths: {
                                              for (final path in _cached)
                                                if (_repository.store
                                                        .getPlaybackProgress(path) !=
                                                    null)
                                                  path,
                                            },
                                            completedPaths:
                                                _repository.store.completedStories,
                                            done: _cachedDone,
                                            total: _cachedTotal,
                                            message: _cacheMessage,
                                            onRetry: _retryCacheJob,
                                            onOpen: _open,
                                            onOpenWithMode: (entry, mode) =>
                                                unawaited(_open(entry, mode: mode)),
                                            onDerive: (entry) =>
                                                unawaited(_deriveEntry(entry)),
                                            onExport: (entry) =>
                                                unawaited(_openExportDialog(entry)),
                                            supportsExport:
                                                _repository.store.supportsExport,
                                            jobs: _cacheJobs,
                                            onToggleJob: _toggleCacheJob,
                                            onRemoveJob: _removeCacheJob,
                                            onToggleDerive: _toggleCacheJobDerive,
                                            onToggleAllJobs: _toggleAllCacheJobs,
                                            onCancelAllJobs: _cancelAllCacheJobs,
                                            onDeleteCached: _deleteCached,
                                            deleting: _deletingCache,
                                            exporting: _hasActiveExports,
                                            comicPagesBytes: _comicPagesBytes,
                                            msrCachedCount: _msrRepository
                                                .cachedTracks
                                                .length,
                                            msrCachedBytes: _msrRepository
                                                .totalCachedBytes,
                                            onClearComicPages: () => unawaited(
                                              _clearComicPagesCache(),
                                            ),
                                            onClearMsrAudio: () => unawaited(
                                              _clearMsrAudioCache(),
                                            ),
                                            onBrowse: () => setState(() {
                                              _page = 0;
                                              _libraryChannel = 'stories';
                                              _activeGroup = null;
                                            }),
                                          ),
                                          SettingsPage(
                                            active: _page == 3,
                                            onOpenCache: _openCache,
                                            settings:
                                                _repository.store.playbackSettings,
                                            onSettingsChanged: _changePlaybackSettings,
                                            concurrency: _repository.store.concurrency,
                                            onConcurrencyChanged: _changeConcurrency,
                                            concurrencyBusy: _movingDirectory,
                                            isMobile: _repository.store.isMobile,
                                            isDesktop: _repository.store.isDesktop,
                                            caching: _hasActiveJobs,
                                            cacheBytes: _cacheBytes,
                                            cacheLocation: _cacheLocation,
                                            mobileDataPrompt:
                                                !_repository.store.mobileDataApproved,
                                            onMobileDataPromptChanged:
                                                _changeMobileDataPrompt,
                                            onOpenDirectory: _openCacheDirectory,
                                            onMoveDirectory: _moveCacheDirectory,
                                            onClearCache: _clearCache,
                                            appVersion: _appVersion,
                                            update: _updateClient,
                                            androidAbi: widget.androidAbi,
                                            onOpenLink: _openExternalLink,
                                            editorDraftBytes: _editorDraftBytes,
                                            editorDraftLocation: _editorDraftLocation,
                                            onOpenEditorDraftDirectory:
                                                _openEditorDraftDirectory,
                                            backupService: _backupService,
                                            backupConfigRepository:
                                                _backupConfigRepository,
                                            onBackupRestored: _handleBackupRestored,
                                            aiSettingsRepository: _aiSettingsRepository,
                                            chatModelAdapter: _chatModelAdapter,
                                            imageGenService: _imageGenService,
                                            mcpHostController: _mcpHostController,
                                            openMcpSettingsNonce: _openMcpSettingsNonce,
                                            openAiSettingsNonce: _openAiSettingsNonce,
                                            openUpdateNonce: _openUpdateNonce,
                                            pendingUpdate: _pendingAutoUpdate,
                                            autoStartUpdateAsset:
                                                _pendingAutoUpdateAsset,
                                            onManualUpdateCheck: () =>
                                                _manualUpdateInteracted = true,
                                            directoryBusy:
                                                _movingDirectory ||
                                                _hasActiveJobs ||
                                                _deletingCache ||
                                                _busy ||
                                                _hasActiveExports,
                                          ),
                                          if (_editorOpened)
                                            TickerMode(
                                              enabled: _page == 4,
                                              child: StoryEditorPage(
                                                key: ValueKey(_editorReloadRevision),
                                                storage: _editorStorage,
                                                store: _repository.store,
                                                settings:
                                                    _repository.store.playbackSettings,
                                                incoming: _editorIncoming,
                                                active: _page == 4,
                                                onPlayProject: _playEditorProject,
                                                onOpenSourceStory:
                                                    _openEditorSourceStory,
                                                sourceStoryTitle: (path) =>
                                                    _entryByPath(path)?.title ?? '',
                                                aiSettingsRepository:
                                                    _aiSettingsRepository,
                                                chatModelAdapter: _chatModelAdapter,
                                                imageGenService: _imageGenService,
                                                loreProvider: _loreProvider,
                                                agentSessionStore: _agentSessionStore,
                                                agentHostHandle: _editorAgentHostHandle,
                                                mcpHostController: _mcpHostController,
                                                onOpenMcpSettings: _openMcpSettings,
                                                onOpenAiSettings: _openAiSettings,
                                              ),
                                            )
                                          else
                                            const SizedBox.shrink(),
                                          CollectionsPage(
                                            collections: _collections,
                                            store: _repository.store,
                                            groups: _groups ?? const <StoryGroup>[],
                                            cachedPaths: _cached,
                                            doctorName: _repository
                                                .store
                                                .playbackSettings
                                                .effectiveDoctorName,
                                            active: _page == 5,
                                            onBack: () => setState(
                                              () => _page = _collectionsReturnPage,
                                            ),
                                            onOpenChapter: (group) => setState(() {
                                              _activeGroup = group;
                                              _page = 0;
                                              _libraryChannel = 'stories';
                                            }),
                                            onReplayQuote: _openLineReplay,
                                            onCharacterReplay: _openCharacterReplay,
                                            onSearchAllLines: _openPersonFulltextSearch,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                            ),
                          ),
                          if (showMsrMiniPlayer)
                            MsrMiniPlayer(
                              controller: _msrAudioController,
                              store: _repository.store,
                              onOpenPlayer: _openMsrNowPlaying,
                              bottomSafeArea:
                                  glassNavigation &&
                                  deriveBar == null &&
                                  agentBar == null,
                            ),
                          ?agentBar,
                          ?deriveBar,
                        ],
                      ),
                    ),
                  ],
                ),
                if (_busy) ...[
                  ModalBarrier(dismissible: false, color: c.bgOverlay),
                  Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: AkPanel(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Center(child: AkSpinner(size: 36)),
                              const SizedBox(height: 16),
                              Text(
                                _busyHeading,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: AkTypography.xl,
                                  fontWeight: FontWeight.w700,
                                  color: c.fg,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                _busyEntry?.title ?? '',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: AkTypography.md,
                                  color: c.fgSecondary,
                                ),
                              ),
                              const SizedBox(height: 20),
                              AkProgress(
                                value: _total == 0 ? null : _done / _total,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                _total == 0
                                    ? '正在读取脚本与资源配置…'
                                    : '已处理 $_done / $_total 个资源',
                                style: TextStyle(
                                  color: c.fgMuted,
                                  fontSize: AkTypography.sm,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          bottomNavigationBar: desktop
              ? null
              : AbsorbPointer(
                  absorbing: _busy,
                  child: glassNavigation
                      ? ClipRect(
                          child: BackdropFilter(
                            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
                            child: navigationBar,
                          ),
                        )
                      : navigationBar,
                ),
        ),
      );
    },
  );

  Widget _sidebar(List<AkNavDestination> destinations, int selectedIndex) {
    final c = AkControlTheme.colorsOf(context);
    return AkSideNav(
      key: const Key('desktop-sidebar'),
      destinations: destinations,
      selectedIndex: selectedIndex,
      onSelected: _selectDestination,
      selectedSubId: _libraryChannel,
      onSubSelected: _selectLibraryChannel,
      header: Container(
        padding: const EdgeInsets.fromLTRB(16, 20, 14, 18),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: c.borderSubtle)),
        ),
        child: Row(
          children: [
            Image.asset(
              'assets/images/app_icon.png',
              width: 26,
              height: 26,
              fit: BoxFit.contain,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '方舟档案室',
                    style: TextStyle(
                      fontSize: AkTypography.lg,
                      fontWeight: FontWeight.w700,
                      color: c.fg,
                    ),
                  ),
                  Text(
                    'ARKARCHIVE',
                    style: AkTypography.overlineStyle.copyWith(
                      fontSize: 9.5,
                      color: c.fgSubtle,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      footer: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Text(
          '剧情浏览与离线阅读',
          style: TextStyle(fontSize: AkTypography.sm, color: c.fgSubtle),
        ),
      ),
    );
  }

  void _selectDestination(int index) => setState(() {
    _page = index == 2 ? 4 : index;
    if (_page == 4) _editorOpened = true;
  });

  void _selectLibraryChannel(String channel) => setState(() {
    _page = 0;
    _libraryChannel = channel;
    if (channel == 'roguelike') {
      _roguelikeOpened = true;
    } else if (channel == 'comic') {
      _comicOpened = true;
    } else if (channel == 'music') {
      _musicOpened = true;
    }
    if (channel != 'stories') {
      _activeGroup = null;
      _showSuggestions = false;
    }
  });

  void _openMsrNowPlaying() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MsrNowPlayingPage(
          controller: _msrAudioController,
          repository: _msrRepository,
          store: _repository.store,
          favorites: _mediaFavorites,
          collections: _collections,
          onOpenExternalLink: _openExternalLink,
        ),
      ),
    );
  }

  Future<void> _clearComicPagesCache() async {
    await _terraRepository.clearComicPagesCache();
    await _refreshCacheInfo();
    if (mounted) {
      AkToast.show(context, '已清理泰拉记事社漫画页面缓存', tone: AkToastTone.success);
    }
  }

  Future<void> _clearMsrAudioCache() async {
    await _msrRepository.clearCachedSongs();
    await _refreshCacheInfo();
    if (mounted) {
      AkToast.show(context, '已清理塞壬唱片离线音频', tone: AkToastTone.success);
    }
  }

  Widget _libraryChannelSwitcher(String currentChannel) {
    final c = AkControlTheme.colorsOf(context);
    final label = switch (currentChannel) {
      'roguelike' => '集成战略',
      'comic' => '泰拉记事社',
      'music' => '塞壬唱片',
      _ => '剧情馆',
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: AkMenuButton<String>(
        key: Key('library-channel-switcher-$currentChannel'),
        tooltip: '切换档案频道',
        mobileSheetTitle: '切换档案频道',
        onSelected: _selectLibraryChannel,
        itemBuilder: (context) => [
          AkMenuEntry<String>(
            value: 'stories',
            icon: Icons.menu_book_outlined,
            label: '剧情馆',
            selected: currentChannel == 'stories',
          ),
          AkMenuEntry<String>(
            value: 'roguelike',
            icon: Icons.explore_outlined,
            label: '集成战略',
            selected: currentChannel == 'roguelike',
          ),
          AkMenuEntry<String>(
            value: 'comic',
            icon: Icons.auto_stories_outlined,
            label: '泰拉记事社',
            selected: currentChannel == 'comic',
          ),
          AkMenuEntry<String>(
            value: 'music',
            icon: Icons.album_outlined,
            label: '塞壬唱片',
            selected: currentChannel == 'music',
          ),
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: AkSpacing.barW,
                height: 20,
                color: c.accent,
              ),
              const SizedBox(width: AkSpacing.s2 + 2),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.title,
                    fontWeight: FontWeight.w700,
                    color: c.fg,
                    height: AkTypography.lhHeading,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(
                Icons.keyboard_arrow_down,
                size: 18,
                color: c.accent,
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openCache() => setState(() {
    if (_page != 2 && _page != 5) _cacheReturnPage = _page;
    _page = 2;
  });

  void _openCollections() => setState(() {
    if (_page != 2 && _page != 5) _collectionsReturnPage = _page;
    _page = 5;
  });

  Widget _collectionsShortcut() => AkIconButton(
    key: const Key('collections-shortcut-btn'),
    size: AkControlSize.sm,
    tooltip: '个人收藏与摘录',
    onPressed: _openCollections,
    icon: Icons.bookmarks_outlined,
  );

  Widget _headerShortcuts({List<Widget> extra = const []}) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final item in extra) ...[item, const SizedBox(width: 2)],
      _collectionsShortcut(),
      const SizedBox(width: 2),
      _cacheShortcut(),
    ],
  );

  Widget _cacheShortcut() {
    final c = AkControlTheme.colorsOf(context);
    final showDot =
        _hasActiveJobs ||
        _cacheJobs.values.any((job) => job.status == CacheJobStatus.failed);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        AkIconButton(
          size: AkControlSize.sm,
          tooltip: '离线与缓存',
          onPressed: _openCache,
          icon: Icons.download_outlined,
        ),
        if (showDot)
          Positioned(
            right: 2,
            top: 2,
            child: IgnorePointer(
              child: Container(width: 6, height: 6, color: c.accent2),
            ),
          ),
      ],
    );
  }

  void _leaveActivity() => setState(() => _activeGroup = null);
  Widget _library() {
    final active = _activeGroup;
    final inSearchResults = _isSearchResultActive;
    final matchedCatalogGroups = inSearchResults
        ? _searchCatalogGroups()
        : const <StoryGroup>[];
    final matchedCatalogEntries = matchedCatalogGroups.fold<int>(
      0,
      (sum, group) => sum + _entries(group).length,
    );

    final catalog = Column(
      children: [
        AkPageHeader(
          key: const Key('catalog-header'),
          title: '剧情馆',
          titleWidget: _libraryChannelSwitcher('stories'),
          trailing: _headerShortcuts(),
          bottom: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: AkSearch(
                      key: const Key('story-search'),
                      controller: _search,
                      focusNode: _searchFocus,
                      hintText: _fulltextPersonName != null
                          ? '在$_fulltextPersonName的台词中搜索…'
                          : '搜索剧情或台词…',
                      onChanged: (value) {
                        final wasActive = _isSearchResultActive;
                        setState(() {
                          _filter = value;
                          if (value.trim().isNotEmpty) {
                            _searchHubActivated = true;
                            if (!wasActive &&
                                _fulltextPersonId == null &&
                                _speakerFilterOverride == null) {
                              _searchScope = _preferredScope;
                            }
                          }
                        });
                      },
                      onSubmitted: (value) {
                        final trimmed = value.trim();
                        _searchFocus.unfocus();
                        setState(() {
                          _showSuggestions = false;
                          if (trimmed.isNotEmpty) {
                            _recordSearchHistory(trimmed);
                            _searchHubActivated = true;
                          }
                        });
                      },
                      onClear: () {
                        setState(() {
                          _filter = '';
                          if (_fulltextPersonId == null &&
                              _speakerFilterOverride == null) {
                            _fulltextStatus = const StoryFulltextStatus();
                          }
                        });
                      },
                    ),
                  ),
                  if (_fulltextPersonId != null &&
                      _fulltextPersonId!.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    AkButton(
                      key: const Key('search-person-chip'),
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.sm,
                      icon: Icons.close,
                      label: _fulltextPersonName ?? _fulltextPersonId!,
                      onPressed: () {
                        setState(() {
                          _fulltextPersonId = null;
                          _fulltextPersonName = null;
                          if (_filter.trim().isEmpty &&
                              _speakerFilterOverride == null) {
                            _fulltextStatus = const StoryFulltextStatus();
                          }
                        });
                      },
                    ),
                  ],
                ],
              ),
              if (!inSearchResults) ...[
                const SizedBox(height: 8),
                AkTabs(
                  selectedIndex: _category,
                  onSelected: _selectCategory,
                  items: [
                    for (var i = 0; i < _categories.length; i++)
                      AkTabItem(
                        key: ValueKey('category-$i'),
                        label: _categories[i],
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              IndexedStack(
                index: inSearchResults ? 1 : 0,
                children: [
                  PageView.builder(
                    key: const PageStorageKey('category-pages'),
                    controller: _categoryPageController,
                    itemCount: _categories.length,
                    onPageChanged: (value) => setState(() => _category = value),
                    itemBuilder: (context, index) => _catalogPage(index),
                  ),
                  if (_searchHubActivated)
                    StorySearchHubResults(
                      key: const Key('story-search-hub-results'),
                      query: _filter,
                      scope: _searchScope,
                      onScopeChanged: (scope) => setState(() {
                        _searchScope = scope;
                        if (_fulltextPersonId == null &&
                            _speakerFilterOverride == null) {
                          _preferredScope = scope;
                        }
                      }),
                      catalogGroups: matchedCatalogGroups,
                      catalogEntryCount: matchedCatalogEntries,
                      catalogCardBuilder: _activityCard,
                      fulltextStatus: _fulltextStatus,
                      personName: _fulltextPersonName,
                      onClearSearch: _clearSearch,
                      fulltextPanel: StoryFulltextPanel(
                        key: const Key('story-fulltext-panel'),
                        query: _filter,
                        personId: _fulltextPersonId,
                        personName: _fulltextPersonName,
                        onClearPerson: () => setState(() {
                          _fulltextPersonId = null;
                          _fulltextPersonName = null;
                          if (_filter.trim().isEmpty &&
                              _speakerFilterOverride == null) {
                            _fulltextStatus = const StoryFulltextStatus();
                          }
                        }),
                        speakerFilter: _speakerFilterOverride,
                        speakerFilterEpoch: _speakerFilterEpoch,
                        engine: _storySearchEngine,
                        engineLoader: _loadStorySearchEngine,
                        onEngineReady: (engine) {
                          if (mounted && _storySearchEngine != engine) {
                            setState(() => _storySearchEngine = engine);
                          }
                        },
                        extraEngine: _loreExtraSearchEngine,
                        extraEngineLoader: _loadLoreExtraSearchEngine,
                        onExtraEngineReady: (extra) {
                          if (mounted && _loreExtraSearchEngine != extra) {
                            setState(() => _loreExtraSearchEngine = extra);
                          }
                        },
                        onOpenExtraHit: _openExtraSearchHit,
                        onStatusChanged: (status) {
                          if (mounted) {
                            setState(() => _fulltextStatus = status);
                          }
                        },
                        onQuerySuggestionTap: _selectSearchQuery,
                        onReplay: _openLineReplay,
                        collections: _collections,
                        doctorName: _repository
                            .store
                            .playbackSettings
                            .effectiveDoctorName,
                      ),
                    )
                  else
                    const SizedBox.shrink(),
                ],
              ),
              if (_showSuggestions)
                StorySearchSuggestionsOverlay(
                  query: _filter,
                  history: _searchHistory,
                  groups: _groups ?? const <StoryGroup>[],
                  speakers:
                      _storySearchEngine?.meta.speakers ??
                      const <SpeakerEntry>[],
                  onSelectQuery: _selectSearchQuery,
                  onSelectSpeaker: _selectSpeakerSuggestion,
                  onRemoveHistory: (item) =>
                      setState(() => _searchHistory.remove(item)),
                  onClearHistory: () => setState(_searchHistory.clear),
                  onDismiss: _dismissSuggestions,
                ),
            ],
          ),
        ),
      ],
    );
    return Column(
      children: [
        if (_playError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: AkNotice(
              text: _playError!,
              tone: AkNoticeTone.danger,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AkButton(
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.xs,
                    onPressed: () => _open(_opening!),
                    label: '重试',
                  ),
                  const SizedBox(width: 4),
                  AkIconButton(
                    size: AkControlSize.xs,
                    tooltip: '关闭错误提示',
                    onPressed: () => setState(() => _playError = null),
                    icon: Icons.close,
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: IndexedStack(
            index: switch (_libraryChannel) {
              'roguelike' => 1,
              'comic' => 2,
              'music' => 3,
              _ => 0,
            },
            children: [
              AkPageTransition(
                transitionKey: (active?.name, active?.entryType),
                depth: active == null ? 0 : 1,
                child: active == null ? catalog : _chapterDetail(active),
              ),
              if (_roguelikeOpened)
                RoguelikeArchivePage(
                  key: const Key('embedded-roguelike-archive'),
                  embedded: true,
                  repository: _roguelikeRepository,
                  store: _repository.store,
                  collections: _collections,
                  headerTitleWidget: _libraryChannelSwitcher('roguelike'),
                  headerTrailing: _headerShortcuts(),
                  onOpenCharacter: (personId) =>
                      unawaited(_openCharacterById(personId)),
                )
              else
                const SizedBox.shrink(),
              if (_comicOpened)
                TerraComicPage(
                  key: const Key('embedded-terra-comic'),
                  repository: _terraRepository,
                  progressStore: _terraProgress,
                  store: _repository.store,
                  favorites: _mediaFavorites,
                  headerTitleWidget: _libraryChannelSwitcher('comic'),
                  headerTrailing: _headerShortcuts(),
                  onOpenExternalLink: _openExternalLink,
                )
              else
                const SizedBox.shrink(),
              if (_musicOpened)
                MsrMusicPage(
                  key: const Key('embedded-msr-music'),
                  repository: _msrRepository,
                  audioController: _msrAudioController,
                  store: _repository.store,
                  favorites: _mediaFavorites,
                  collections: _collections,
                  headerTitleWidget: _libraryChannelSwitcher('music'),
                  headerTrailing: _headerShortcuts(),
                  onOpenExternalLink: _openExternalLink,
                )
              else
                const SizedBox.shrink(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _catalogPage(int category) {
    final groups = _browseGroups(category);
    final pageCount =
        (groups.length + _catalogPageSize - 1) ~/ _catalogPageSize;
    final page = (_catalogPages[category] ?? 0).clamp(
      0,
      pageCount == 0 ? 0 : pageCount - 1,
    );
    final start = page * _catalogPageSize;
    final pageGroups = groups.skip(start).take(_catalogPageSize).toList();
    return KeyedSubtree(
      key: PageStorageKey('catalog-$category-$page'),
      child: CustomScrollView(
        key: PageStorageKey('chapters-$category'),
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Text(
                _groups == null
                    ? '正在读取剧情索引'
                    : '${groups.length} 个篇章 · ${groups.fold<int>(0, (sum, group) => sum + group.entries.length)} 幕',
                style: TextStyle(
                  color: AkControlTheme.colorsOf(context).fgMuted,
                  fontSize: AkTypography.sm,
                ),
              ),
            ),
          ),
          _catalogBody(pageGroups, category),
          if (pageCount > 1)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    AkIconButton(
                      size: AkControlSize.sm,
                      tooltip: '上一页',
                      onPressed: page == 0
                          ? null
                          : () => setState(
                              () => _catalogPages[category] = page - 1,
                            ),
                      icon: Icons.chevron_left,
                    ),
                    const SizedBox(width: 6),
                    AkMenuButton<int>(
                      tooltip: '选择页码',
                      mobileSheetTitle: '选择页码',
                      onSelected: (value) =>
                          setState(() => _catalogPages[category] = value),
                      itemBuilder: (context) => [
                        for (var index = 0; index < pageCount; index++)
                          AkMenuEntry(
                            value: index,
                            label: '第 ${index + 1} 页',
                            selected: index == page,
                          ),
                      ],
                      child: Container(
                        height: 28,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: AkControlTheme.colorsOf(context).bgSurface2,
                          border: Border.all(
                            color: AkControlTheme.colorsOf(context)
                                .borderStrong,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              '${page + 1} / $pageCount',
                              style: AkTypography.tacticalCode.copyWith(
                                fontSize: AkTypography.sm,
                                color: AkControlTheme.colorsOf(context)
                                    .fgSecondary,
                              ),
                            ),
                            const SizedBox(width: 2),
                            Icon(
                              Icons.arrow_drop_down,
                              size: 16,
                              color: AkControlTheme.colorsOf(context).fgMuted,
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    AkIconButton(
                      size: AkControlSize.sm,
                      tooltip: '下一页',
                      onPressed: page + 1 == pageCount
                          ? null
                          : () => setState(
                              () => _catalogPages[category] = page + 1,
                            ),
                      icon: Icons.chevron_right,
                    ),
                  ],
                ),
              ),
            ),
          const SliverToBoxAdapter(
            child: SafeArea(
              top: false,
              left: false,
              right: false,
              child: SizedBox.shrink(),
            ),
          ),
        ],
      ),
    );
  }

  void _selectCategory(int category) {
    if (_categoryPageController.hasClients) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _categoryPageController.jumpToPage(category);
      } else {
        _categoryPageController.animateToPage(
          category,
          duration: AkMotion.normal,
          curve: AkMotion.ease,
        );
      }
    }
    setState(() => _category = category);
  }

  Widget _catalogBody(List<StoryGroup> groups, int category) {
    Widget? status;
    if (_indexError != null) {
      status = AkEmpty(
        icon: Icons.wifi_off,
        title: '暂时无法读取目录',
        message: _indexError!,
        action: AkButton(
          variant: AkButtonVariant.outline,
          onPressed: _loadIndex,
          icon: Icons.refresh,
          label: '重新加载目录',
        ),
      );
    } else if (_groups == null) {
      status = const AkEmpty(
        icon: Icons.hourglass_empty,
        title: '正在从 PRTS 读取剧情目录…',
        message: '首次加载需要网络连接。',
        action: AkSpinner(size: 26),
      );
    } else if (groups.isEmpty) {
      status = AkEmpty(
        icon: Icons.search_off,
        title: '没有匹配的剧情',
        message: '试试其他关键词或切换分类。',
        action: AkButton(
          variant: AkButtonVariant.outline,
          onPressed: () {
            _search.clear();
            setState(() {
              _filter = '';
              _catalogPages.clear();
            });
            _selectCategory(0);
          },
          label: '查看全部剧情',
        ),
      );
    }
    if (status != null) {
      return SliverFillRemaining(hasScrollBody: false, child: status);
    }
    return SliverPadding(
      padding: const EdgeInsets.all(20),
      sliver: SliverList.builder(
        itemCount: groups.length,
        itemBuilder: (context, index) => _activityCard(groups[index]),
      ),
    );
  }

  ({int cached, int active, int total}) _groupCacheStats(StoryGroup group) {
    var cached = 0;
    var active = 0;
    for (final entry in group.entries) {
      if (_cached.contains(entry.path)) {
        cached++;
      } else if (_cacheJobs[entry.path] case final job?
          when _isJobActive(job)) {
        active++;
      }
    }
    return (cached: cached, active: active, total: group.entries.length);
  }

  Future<void> _toggleFavoriteChapter(StoryGroup group) async {
    try {
      final added = await _collections.toggleChapter(group);
      if (!mounted) return;
      AkToast.show(
        context,
        added ? '已收藏章节「${group.name}」' : '已取消收藏「${group.name}」',
        tone: AkToastTone.info,
      );
    } catch (_) {
      if (!mounted) return;
      AkToast.show(context, '收藏保存失败，请检查存储权限或稍后重试', tone: AkToastTone.danger);
    }
  }

  Future<void> _copyText(String text, String message) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        AkToast.show(context, message, tone: AkToastTone.success);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '复制失败，请重试', tone: AkToastTone.danger);
      }
    }
  }

  Future<void> _clearStoryProgress(StoryEntry entry) async {
    try {
      await _repository.store.removePlaybackProgress(entry.path);
      if (mounted) {
        setState(() {});
        AkToast.show(context, '已清除观看进度', tone: AkToastTone.info);
      }
    } catch (_) {
      if (mounted) {
        AkToast.show(context, '清除进度失败，请稍后重试', tone: AkToastTone.danger);
      }
    }
  }

  List<AkMenuEntry<String>> _groupMenuEntries(
    StoryGroup group, {
    required bool includeOpen,
  }) {
    final stats = _groupCacheStats(group);
    final allCached = stats.total > 0 && stats.cached == stats.total;
    final remaining = stats.total - stats.cached - stats.active;
    final favorited = _collections.isChapterFavorited(group);
    return [
      if (includeOpen) ...[
        AkMenuEntry.header(group.name),
        const AkMenuEntry(
          value: 'open',
          icon: Icons.folder_open_outlined,
          label: '进入章节',
        ),
      ],
      AkMenuEntry(
        value: 'favorite',
        icon: favorited
            ? Icons.bookmark_remove_outlined
            : Icons.bookmark_add_outlined,
        label: favorited ? '取消收藏章节' : '收藏章节',
      ),
      AkMenuEntry(
        value: 'cache_all',
        icon: allCached
            ? Icons.offline_pin_outlined
            : Icons.download_for_offline_outlined,
        enabled:
            remaining > 0 && !_busy && !_deletingCache && !_movingDirectory,
        label: allCached
            ? '整章已缓存'
            : remaining == 0
            ? '本章缓存中'
            : stats.cached > 0
            ? '缓存剩余 $remaining 幕'
            : '缓存整章（${stats.total} 幕）',
      ),
      if (stats.cached > 0)
        AkMenuEntry(
          value: 'delete_cached',
          icon: Icons.delete_outline,
          danger: true,
          enabled:
              !_busy &&
              !_deletingCache &&
              !_movingDirectory &&
              !_hasActiveExports,
          label: '删除本章缓存（${stats.cached} 幕）',
        ),
      const AkMenuEntry.divider(),
      const AkMenuEntry(
        value: 'copy_name',
        icon: Icons.copy_outlined,
        label: '复制章节名称',
      ),
    ];
  }

  void _handleGroupMenuAction(StoryGroup group, String action) {
    switch (action) {
      case 'open':
        setState(() => _activeGroup = group);
      case 'cache_all':
        unawaited(_cacheGroup(group));
      case 'favorite':
        unawaited(_toggleFavoriteChapter(group));
      case 'delete_cached':
        final cachedEntries = group.entries
            .where((entry) => _cached.contains(entry.path))
            .toList();
        if (cachedEntries.isNotEmpty) {
          unawaited(_deleteCached(cachedEntries));
        }
      case 'copy_name':
        unawaited(_copyText(group.name, '已复制章节名称'));
    }
  }

  List<AkMenuEntry<String>> _stageMenuEntries(
    StoryEntry entry, {
    required bool includeHeader,
  }) {
    final hasProgress =
        _repository.store.getPlaybackProgress(entry.path) != null;
    final job = _cacheJobs[entry.path];
    final activeJob = job != null && _isJobActive(job);
    final isCached = _cached.contains(entry.path);
    final preferScript =
        _repository.store.playbackSettings.storyOpenMode ==
        StoryOpenMode.script;
    final canOpen = !_busy && !_deletingCache && !_movingDirectory;
    final theaterEntry = AkMenuEntry(
      value: 'play_theater',
      label: '剧场播放',
      icon: Icons.play_arrow,
      enabled: canOpen,
    );
    final scriptEntry = AkMenuEntry(
      value: 'read_script',
      label: '剧本阅读',
      icon: Icons.menu_book_outlined,
      enabled: canOpen,
    );
    return [
      if (includeHeader)
        AkMenuEntry.header(entry.name.isEmpty ? entry.title : entry.name),
      if (preferScript) ...[
        scriptEntry,
        theaterEntry,
      ] else ...[
        theaterEntry,
        scriptEntry,
      ],
      const AkMenuEntry.divider(),
      AkMenuEntry(
        value: 'derive',
        label: activeJob ? '派生到创作（缓存中…）' : '派生到创作',
        icon: Icons.edit_note,
        enabled: !_busy && !_deletingCache && !_movingDirectory,
      ),
      if (isCached)
        AkMenuEntry(
          value: 'delete_cache',
          icon: Icons.delete_outline,
          danger: true,
          enabled:
              !activeJob &&
              !_busy &&
              !_deletingCache &&
              !_movingDirectory &&
              !_hasActiveExports,
          label: '删除此幕缓存',
        )
      else
        AkMenuEntry(
          value: 'cache',
          icon: Icons.download_outlined,
          enabled: !activeJob && !_busy && !_deletingCache && !_movingDirectory,
          label: activeJob ? '缓存中' : '缓存',
        ),
      if (_repository.store.supportsExport)
        AkMenuEntry(
          value: 'export',
          icon: Icons.collections_outlined,
          enabled: !activeJob && !_deletingCache && !_movingDirectory,
          label: _exportMenuLabelText(entry),
        ),
      const AkMenuEntry.divider(),
      if (hasProgress)
        AkMenuEntry(
          value: 'clear_progress',
          icon: Icons.history_toggle_off,
          enabled: !_busy,
          label: '清除观看进度',
        ),
      const AkMenuEntry(
        value: 'copy_title',
        icon: Icons.copy_outlined,
        label: '复制幕次标题',
      ),
    ];
  }

  void _handleStageMenuAction(StoryEntry entry, String action) {
    switch (action) {
      case 'read_script':
        unawaited(_open(entry, mode: StoryOpenMode.script));
      case 'play_theater':
        unawaited(_open(entry, mode: StoryOpenMode.theater));
      case 'cache':
        unawaited(_cacheEntry(entry));
      case 'delete_cache':
        unawaited(_deleteCached([entry]));
      case 'derive':
        unawaited(_deriveEntry(entry));
      case 'export':
        unawaited(_openExportDialog(entry));
      case 'clear_progress':
        unawaited(_clearStoryProgress(entry));
      case 'copy_title':
        unawaited(_copyText(entry.title, '已复制幕次标题'));
    }
  }

  Widget _activityCard(StoryGroup group) {
    final c = AkControlTheme.colorsOf(context);
    final stats = _groupCacheStats(group);
    final allCached = stats.total > 0 && stats.cached == stats.total;
    final favorited = _collections.isChapterFavorited(group);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AkContextMenuRegion<String>(
        key: ValueKey('chapter-context-${group.name}'),
        enableLongPress: true,
        mobileSheetTitle: group.name,
        itemBuilder: (context, _) =>
            _groupMenuEntries(group, includeOpen: true),
        onSelected: (action) => _handleGroupMenuAction(group, action),
        child: AkPanel(
          padding: EdgeInsets.zero,
          child: Stack(
            children: [
              if (_activityCovers[group.id] case final imageUrl?
                  when imageUrl.isNotEmpty)
                Positioned.fill(
                  child: ClipRect(
                    child: LayoutBuilder(
                      builder: (context, constraints) => Align(
                        alignment: group.id.startsWith('story_')
                            ? Alignment.topRight
                            : Alignment.centerRight,
                        child: IgnorePointer(
                          child: Transform.scale(
                            scale: group.id.startsWith('story_') ? 2 : 1,
                            alignment: Alignment.topRight,
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (bounds) => const LinearGradient(
                                colors: [
                                  Colors.transparent,
                                  Color(0x33000000),
                                  Color(0xB3000000),
                                ],
                                stops: [0.1, 0.55, 1.0],
                              ).createShader(bounds),
                              child: Image.network(
                                imageUrl,
                                height: constraints.maxHeight,
                                fit: BoxFit.fitHeight,
                                alignment: Alignment.centerRight,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              AkListItem(
                key: ValueKey('chapter-${group.name}'),
                padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
                title: Row(
                  children: [
                    if (favorited) ...[
                      Icon(Icons.bookmark, size: 15, color: c.accent),
                      const SizedBox(width: 4),
                    ],
                    Expanded(
                      child: Text(
                        group.name,
                        style: TextStyle(
                          fontSize: AkTypography.lg,
                          fontWeight: FontWeight.w600,
                          color: c.fg,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                subtitle: Text(
                  '${_categories[_categoryOf(group)]} · ${_entries(group).length} 幕${allCached
                      ? ' · 已全部缓存'
                      : stats.active > 0
                      ? ' · 缓存中'
                      : ''}',
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AkMenuButton<String>(
                      size: AkControlSize.sm,
                      tooltip: '${group.name}的更多操作',
                      mobileSheetTitle: group.name,
                      onSelected: (value) =>
                          _handleGroupMenuAction(group, value),
                      itemBuilder: (context) =>
                          _groupMenuEntries(group, includeOpen: false),
                    ),
                    Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
                  ],
                ),
                onTap: () => setState(() => _activeGroup = group),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chapterDetail(StoryGroup group) {
    final c = AkControlTheme.colorsOf(context);
    final entries = _entries(group);
    final stats = _groupCacheStats(group);
    final allCached = stats.total > 0 && stats.cached == stats.total;
    final remaining = stats.total - stats.cached - stats.active;
    final favorited = _collections.isChapterFavorited(group);
    return Column(
      children: [
        AkPageHeader(
          key: const Key('chapter-header'),
          title: group.name,
          trailing: _headerShortcuts(
            extra: [
              AkIconButton(
                key: const Key('chapter-favorite-btn'),
                size: AkControlSize.sm,
                tooltip: favorited ? '取消收藏章节' : '收藏章节',
                selected: favorited,
                icon: favorited ? Icons.bookmark : Icons.bookmark_border,
                onPressed: () => unawaited(_toggleFavoriteChapter(group)),
              ),
            ],
          ),
          leading: AkIconButton(
            size: AkControlSize.sm,
            tooltip: '返回剧情馆',
            onPressed: _leaveActivity,
            icon: Icons.arrow_back,
          ),
        ),
        Expanded(
          child: CustomScrollView(
            key: PageStorageKey('stages-${group.name}'),
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
                  child: Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        '${_categories[_categoryOf(group)]} · ${entries.length} 幕${stats.cached > 0 ? ' · 已缓存 ${stats.cached}/${stats.total}' : ''}',
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          color: c.fgMuted,
                        ),
                      ),
                      if (allCached)
                        const AkTag('整章已缓存', tone: AkTagTone.successSoft)
                      else if (remaining == 0 && stats.active > 0)
                        AkButton(
                          key: const Key('chapter-cache-queue-btn'),
                          variant: AkButtonVariant.outline,
                          size: AkControlSize.xs,
                          icon: Icons.downloading,
                          label: '缓存中（${stats.cached}/${stats.total}）',
                          onPressed: _openCache,
                        )
                      else
                        AkButton(
                          key: const Key('chapter-cache-all-btn'),
                          variant: AkButtonVariant.outline,
                          size: AkControlSize.xs,
                          icon: Icons.download_for_offline_outlined,
                          label: stats.cached > 0
                              ? '缓存剩余 $remaining 幕'
                              : '缓存整章（${stats.total} 幕）',
                          onPressed: _busy || _deletingCache || _movingDirectory
                              ? null
                              : () => unawaited(_cacheGroup(group)),
                        ),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.all(20),
                sliver: SliverList.builder(
                  itemCount: entries.length,
                  itemBuilder: (context, index) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: AkPanel(
                      padding: EdgeInsets.zero,
                      child: _stageRow(entries[index]),
                    ),
                  ),
                ),
              ),
              const SliverToBoxAdapter(
                child: SafeArea(
                  top: false,
                  left: false,
                  right: false,
                  child: SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _exportMenuLabelText(StoryEntry entry) {
    final job = _exportJobs[entry.path];
    if (job == null) return '导出素材…';
    if (job.status == ExportJobStatus.running) {
      final percent = (job.progress * 100).round();
      return job.total == 0 ? '导出中…' : '导出中 $percent%';
    }
    final result = job.result;
    if (result != null && result.completed) return '已导出，点击查看';
    if (result != null) return '部分失败，点击查看';
    return '查看导出结果';
  }

  Widget _stageRow(StoryEntry entry) {
    final c = AkControlTheme.colorsOf(context);
    final hasProgress =
        _repository.store.getPlaybackProgress(entry.path) != null;
    final completed = _repository.store.completedStories.contains(entry.path);
    final job = _cacheJobs[entry.path];
    final activeJob = job != null && _isJobActive(job);
    final hasMeta =
        hasProgress ||
        completed ||
        activeJob ||
        entry.code.isNotEmpty ||
        entry.tag.isNotEmpty ||
        _cached.contains(entry.path);
    return AkContextMenuRegion<String>(
      key: ValueKey('stage-context-${entry.path}'),
      enableLongPress: true,
      mobileSheetTitle: entry.title,
      itemBuilder: (context, _) =>
          _stageMenuEntries(entry, includeHeader: true),
      onSelected: (action) => _handleStageMenuAction(entry, action),
      child: AkListItem(
        key: ValueKey(entry.path),
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        onTap: () => _open(entry),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasMeta) ...[
              Wrap(
                spacing: 6,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (hasProgress)
                    AkTag(
                      '继续观看',
                      key: ValueKey('continue-${entry.path}'),
                      tone: AkTagTone.warningSoft,
                    ),
                  if (!hasProgress && completed)
                    AkTag(
                      '已看完',
                      key: ValueKey('completed-${entry.path}'),
                      tone: AkTagTone.successSoft,
                    ),
                  if (entry.code.isNotEmpty)
                    Text(
                      entry.code,
                      style: AkTypography.tacticalCode.copyWith(
                        color: c.fgMuted,
                        fontSize: AkTypography.md,
                      ),
                    ),
                  if (entry.tag.isNotEmpty)
                    AkTag(entry.tag, tone: AkTagTone.subtle),
                  if (activeJob)
                    Tooltip(
                      message: '缓存中',
                      child: Icon(
                        Icons.downloading,
                        size: 15,
                        color: c.success,
                      ),
                    )
                  else if (_cached.contains(entry.path))
                    Tooltip(
                      message: '已缓存',
                      child: Icon(
                        Icons.offline_pin_outlined,
                        size: 15,
                        color: c.accent,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 6),
            ],
            Text(
              entry.name.isEmpty ? entry.title : entry.name,
              style: TextStyle(
                fontSize: AkTypography.body,
                fontWeight: FontWeight.w500,
                color: c.fg,
                height: 1.45,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        trailing: AkMenuButton<String>(
          size: AkControlSize.sm,
          tooltip: '${entry.title}的更多操作',
          mobileSheetTitle: entry.title,
          onSelected: (value) => _handleStageMenuAction(entry, value),
          itemBuilder: (context) =>
              _stageMenuEntries(entry, includeHeader: false),
        ),
      ),
    );
  }

  @override
  void dispose() {
    for (final job in _cacheJobs.values) {
      job.control.cancel();
    }
    for (final job in _exportJobs.values) {
      job.control.cancel();
    }
    unawaited(_cacheNetworkSubscription?.cancel());
    HardwareKeyboard.instance.removeHandler(_handleHardwareKey);
    _categoryPageController.dispose();
    _collections.removeListener(_onCollectionsChanged);
    _collections.dispose();
    _msrAudioController.removeListener(_onMsrPlayerChanged);
    _msrRepository.removeListener(_onMsrPlayerChanged);
    _msrAudioController.dispose();
    _msrRepository.dispose();
    _terraRepository.dispose();
    _terraProgress.dispose();
    _mediaFavorites.dispose();
    _editorAgentHostHandle.removeListener(_onEditorAgentHostChanged);
    _editorAgentHostHandle.dispose();
    _mcpHostController?.dispose();
    _searchFocus.removeListener(_onSearchFocusChanged);
    _searchFocus.dispose();
    _search.dispose();
    if (_ownsUpdateClient) _updateClient.close();
    _ownedAssets?.close();
    super.dispose();
  }
}

class _LazyFileAgentSessionStore implements AgentSessionStore {
  _LazyFileAgentSessionStore({required this.directoryProvider});

  final Future<String?> Function() directoryProvider;
  Future<AgentSessionStore>? _delegate;
  final MemoryAgentSessionStore _fallback = MemoryAgentSessionStore();

  Future<AgentSessionStore> _resolve() => _delegate ??= _create();

  Future<AgentSessionStore> _create() async {
    try {
      final path = await directoryProvider();
      if (path != null && path.isNotEmpty) {
        return FileAgentSessionStore(Directory(path));
      }
    } catch (_) {
      // 草稿目录不可用时回退内存实现，避免阻断内置剧情助手。
    }
    return _fallback;
  }

  @override
  Future<AgentProjectSessionData> read(String projectId) async =>
      (await _resolve()).read(projectId);

  @override
  Future<void> write(String projectId, AgentProjectSessionData data) async =>
      (await _resolve()).write(projectId, data);

  @override
  Future<AgentConversationData?> readConversation(
    String projectId,
    String conversationId,
  ) async => (await _resolve()).readConversation(projectId, conversationId);

  @override
  Future<void> writeConversation(
    String projectId,
    AgentConversationData data,
  ) async => (await _resolve()).writeConversation(projectId, data);

  @override
  Future<void> deleteConversation(
    String projectId,
    String conversationId,
  ) async => (await _resolve()).deleteConversation(projectId, conversationId);

  @override
  Future<void> deleteAllConversations(String projectId) async =>
      (await _resolve()).deleteAllConversations(projectId);

  @override
  Future<void> deleteForProject(String projectId) async =>
      (await _resolve()).deleteForProject(projectId);

  @override
  Future<void> cleanupTempForProject(String projectId) async =>
      (await _resolve()).cleanupTempForProject(projectId);

  @override
  Future<void> writeTemp(
    String projectId,
    String name,
    Uint8List bytes,
  ) async => (await _resolve()).writeTemp(projectId, name, bytes);

  @override
  Future<Uint8List?> readTemp(String projectId, String name) async =>
      (await _resolve()).readTemp(projectId, name);

  @override
  Future<void> removeTemp(String projectId, String name) async =>
      (await _resolve()).removeTemp(projectId, name);

  @override
  Future<List<String>> listTemp(String projectId) async =>
      (await _resolve()).listTemp(projectId);

  @override
  Future<int> tempSizeForProject(String projectId) async =>
      (await _resolve()).tempSizeForProject(projectId);
}

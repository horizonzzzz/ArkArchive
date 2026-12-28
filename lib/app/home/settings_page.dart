import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:arknights_story_player/story_player/data/media_catalog.dart';
import 'package:arknights_story_player/story_player/data/playback_settings.dart';
import 'package:arknights_story_player/story_player/data/story_repository.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings_panel.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart';
import 'package:arknights_story_player/story_editor/agent/image_gen_service.dart';
import 'package:arknights_story_player/story_editor/mcp/mcp_ipc_host.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import 'package:arknights_story_player/app/backup/backup_config.dart';
import 'package:arknights_story_player/app/backup/backup_service.dart';
import 'package:arknights_story_player/app/backup/backup_settings_panel.dart';
import 'package:arknights_story_player/app/theme/app_theme.dart';
import 'package:arknights_story_player/app/update/app_update.dart';

/// 关于页中更新检查的状态机。
enum _UpdatePhase { idle, checking, latest, available, failed }

/// 创作设置的二级子页面。
enum _EditorSubpage { chat, image, mcp }

/// 单个更新资产的下载状态。
class _AssetDownload {
  bool cancelled = false;
  int received = 0;
  int? total;
  String? savedPath;
  String? error;

  /// 当前下载源主机名；换源时变化，用于界面提示。
  String? sourceHost;

  /// 最近 3 秒的（时间戳, 已下载字节）样本，用于计算实时速度。
  final List<MapEntry<int, int>> speedSamples = [];
  double? speedBytesPerSecond;

  bool get active => savedPath == null && error == null;
}

class SettingsPage extends StatefulWidget {
  const SettingsPage({
    super.key,
    required this.concurrency,
    required this.onConcurrencyChanged,
    required this.isMobile,
    required this.isDesktop,
    required this.caching,
    required this.onOpenDirectory,
    required this.onMoveDirectory,
    required this.directoryBusy,
    required this.onClearCache,
    this.concurrencyBusy = false,
    this.cacheBytes,
    this.cacheLocation,
    this.active = true,
    this.settings = const PlaybackSettings(),
    this.onSettingsChanged,
    this.probe,
    this.mobileDataPrompt = true,
    this.onMobileDataPromptChanged,
    this.onOpenCache,
    this.appVersion,
    this.update,
    this.onOpenLink,
    this.androidAbi,
    this.editorDraftBytes,
    this.editorDraftLocation,
    this.onOpenEditorDraftDirectory,
    this.backupService,
    this.backupConfigRepository,
    this.onBackupRestored,
    this.aiSettingsRepository,
    this.chatModelAdapter,
    this.imageGenService,
    this.mcpIpcHost,
    this.onMcpEnabledChanged,
    this.mcpExecutablePath,
  });
  final bool concurrencyBusy;
  final bool active;
  final PlaybackSettings settings;
  final ValueChanged<PlaybackSettings>? onSettingsChanged;
  final Future<bool> Function(Uri)? probe;
  final int concurrency;
  final ValueChanged<int> onConcurrencyChanged;
  final bool isMobile;
  final bool isDesktop;
  final bool caching;
  final int? cacheBytes;
  final String? cacheLocation;
  final VoidCallback onOpenDirectory;
  final VoidCallback onMoveDirectory;
  final bool directoryBusy;
  final VoidCallback onClearCache;
  final VoidCallback? onOpenCache;

  /// 移动端非 Wi-Fi 缓存前是否提示确认；关闭后不再弹确认框。
  final bool mobileDataPrompt;
  final ValueChanged<bool>? onMobileDataPromptChanged;

  /// 当前应用版本号，例如 `0.4.0`；由启动页从 package_info 获取后传入。
  final String? appVersion;

  /// 更新检查服务；为 null 时关于页只展示版本与说明，不提供检查入口。
  final AppUpdateClient? update;

  /// 打开外部链接（项目主页、发布页与浏览器下载更新包）。
  final void Function(Uri uri)? onOpenLink;

  /// 设备 Android 架构（如 `arm64-v8a`）；为 null 时关于页自动探测。
  final String? androidAbi;

  /// 本地创作草稿占用字节数；为 null 表示暂不可读取。
  final int? editorDraftBytes;

  /// 桌面端本地创作草稿目录路径。
  final String? editorDraftLocation;

  /// 打开本地创作草稿目录（桌面端）。
  final VoidCallback? onOpenEditorDraftDirectory;

  /// 远程备份服务；与 [backupConfigRepository] 同时提供时展示「数据备份」分类。
  final BackupService? backupService;
  final BackupConfigRepository? backupConfigRepository;
  final void Function(RestoreResult result)? onBackupRestored;

  /// 应用级 AI 设置仓库；为 null 时不展示「剧情助手」设置区。
  final AiSettingsRepository? aiSettingsRepository;
  final ChatModelAdapter? chatModelAdapter;
  final ImageGenService? imageGenService;
  final McpIpcHost? mcpIpcHost;
  final ValueChanged<bool>? onMcpEnabledChanged;

  /// 桌面端测试或自定义覆盖用的 MCP 可执行文件绝对路径。
  final String? mcpExecutablePath;
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  int? _category;
  _EditorSubpage? _editorSubpage;
  late PlaybackSettings _settings = widget.settings;
  late final TextEditingController _doctorNameCtrl = TextEditingController(
    text: widget.settings.doctorName,
  );
  final FocusNode _doctorNameFocus = FocusNode();
  bool _checking = false;
  String _indexStatus = '未检测', _assetStatus = '未检测';
  _UpdatePhase _updatePhase = _UpdatePhase.idle;
  AppUpdate? _update;
  String? _updateError;
  final Map<String, _AssetDownload> _downloads = {};

  /// 探测到的 Android 架构；null 表示未知或非 Android。
  String? _androidAbi;

  AiSettings _aiSettings = const AiSettings();
  Map<String, bool> _providerKeyStatuses = const <String, bool>{};
  bool _chatKeyConfigured = false;
  bool _imageKeyConfigured = false;
  List<String> _chatModelCandidates = const [];
  List<DiscoveredModelInfo> _chatDiscoveredModels = const [];
  List<String> _imageModelCandidates = const [];
  List<DiscoveredModelInfo> _imageDiscoveredModels = const [];
  Future<void> _aiSaveQueue = Future<void>.value();
  String? _aiNotice;
  AkNoticeTone _aiNoticeTone = AkNoticeTone.info;

  /// Android 支持应用内下载并拉起系统安装器；iOS 仍交给系统浏览器。
  bool get _androidInApp => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _doctorNameFocus.addListener(_onDoctorNameFocusChanged);
    if (widget.androidAbi == null) unawaited(_detectAndroidAbi());
    widget.mcpIpcHost?.addListener(_onMcpHostChanged);
    unawaited(_loadAiSettings());
  }

  void _normalizeDoctorNameInput() {
    final sanitized = PlaybackSettings.sanitizeDoctorName(_doctorNameCtrl.text);
    if (_doctorNameCtrl.text != sanitized) {
      _doctorNameCtrl.value = TextEditingValue(
        text: sanitized,
        selection: TextSelection.collapsed(offset: sanitized.length),
      );
    }
    if (sanitized != _settings.doctorName) {
      _changeSettings(_settings.copyWith(doctorName: sanitized));
    }
  }

  void _onDoctorNameFocusChanged() {
    if (!_doctorNameFocus.hasFocus) {
      _normalizeDoctorNameInput();
    }
  }

  bool get _hasBackup =>
      widget.backupService != null && widget.backupConfigRepository != null;

  /// 网络设置分类在 categories 中的下标。
  int get _networkCategory => _hasBackup ? 4 : 3;

  /// 下钻设置分类；进入网络设置时自动检测一次，无需手动触发。
  void _openCategory(int index) {
    setState(() {
      _category = index;
      _editorSubpage = null;
    });
    if (index == _networkCategory) _diagnose();
  }

  void _openEditorSubpage(_EditorSubpage subpage) {
    setState(() => _editorSubpage = subpage);
  }

  void _popSettingsPage() {
    setState(() {
      if (_category == 1 && _editorSubpage != null) {
        _editorSubpage = null;
      } else {
        _category = null;
        _editorSubpage = null;
      }
    });
  }

  void _changeSettings(PlaybackSettings value) {
    setState(() => _settings = value);
    widget.onSettingsChanged?.call(value);
  }

  Future<void> _diagnose() async {
    final probe = widget.probe;
    if (probe == null || _checking) return;
    setState(() {
      _checking = true;
      _indexStatus = _assetStatus = '检测中';
    });
    Future<String> check(Uri uri) async {
      try {
        return await probe(uri) ? '连接成功' : '连接失败';
      } catch (_) {
        return '连接失败';
      }
    }

    final results = await Future.wait([
      check(StoryRepository.indexUri),
      check(MediaCatalog.tableUris[1]),
    ]);
    if (!mounted) return;
    setState(() {
      _indexStatus = results[0];
      _assetStatus = results[1];
      _checking = false;
    });
  }

  @override
  void didUpdateWidget(covariant SettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings != widget.settings) {
      _settings = widget.settings;
      // 编辑聚焦期间不覆写控制器，避免打断中文 IME 组合或把光标强制弹回末尾。
      if (!_doctorNameFocus.hasFocus &&
          _doctorNameCtrl.text != widget.settings.doctorName) {
        _doctorNameCtrl.value = TextEditingValue(
          text: widget.settings.doctorName,
          selection: TextSelection.collapsed(
            offset: widget.settings.doctorName.length,
          ),
        );
      }
    }
    if (oldWidget.mcpIpcHost != widget.mcpIpcHost) {
      oldWidget.mcpIpcHost?.removeListener(_onMcpHostChanged);
      widget.mcpIpcHost?.addListener(_onMcpHostChanged);
    }
    if (oldWidget.aiSettingsRepository != widget.aiSettingsRepository) {
      unawaited(_loadAiSettings());
    }
    if (oldWidget.active && !widget.active) {
      _category = null;
      _editorSubpage = null;
    }
    if (!widget.isDesktop && _editorSubpage == _EditorSubpage.mcp) {
      _editorSubpage = null;
    }
  }

  @override
  void dispose() {
    widget.mcpIpcHost?.removeListener(_onMcpHostChanged);
    _doctorNameFocus.removeListener(_onDoctorNameFocusChanged);
    _doctorNameFocus.dispose();
    _doctorNameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !widget.active || (_category == null && _editorSubpage == null),
    onPopInvokedWithResult: (didPop, result) {
      if (!didPop && widget.active && _category != null) {
        _popSettingsPage();
      }
    },
    child: LayoutBuilder(
      builder: (context, constraints) {
        final categories = [
          (Icons.tune, '基础设置', '主题、默认打开模式、博士称呼与播放速度'),
          (Icons.edit_note, '创作设置', '编辑器偏好、AI 助手与本地草稿'),
          (Icons.storage_outlined, '缓存设置', '缓存占用、下载并发与本地文件'),
          if (_hasBackup)
            (Icons.cloud_sync_outlined, '数据备份', 'WebDAV / S3 远程备份进度、收藏与创作'),
          (Icons.public, '网络设置', '检查剧情与素材连接'),
          (Icons.info_outline, '关于', '版本、更新与开源信息'),
        ];
        final c = AkControlTheme.colorsOf(context);
        final wide = constraints.maxWidth >= 880;
        final activeEditorSubpage =
            _category == 1 && widget.aiSettingsRepository != null
            ? (_editorSubpage == _EditorSubpage.mcp && !widget.isDesktop
                  ? null
                  : _editorSubpage)
            : null;
        final headerTitle = switch (activeEditorSubpage) {
          _EditorSubpage.chat => '对话模型',
          _EditorSubpage.image => '图片生成',
          _EditorSubpage.mcp => '外部 Agent（MCP）',
          null => _category == null ? '系统设置' : categories[_category!].$2,
        };
        final headerSubtitle = activeEditorSubpage == null ? '' : '创作设置';
        final content = switch (_category) {
          0 => _playback(),
          1 when activeEditorSubpage != null => _editorSubpageView(
            activeEditorSubpage,
          ),
          1 => _editor(),
          2 => _storage(wide),
          3 when _hasBackup => BackupSettingsPanel(
            service: widget.backupService!,
            configRepository: widget.backupConfigRepository!,
            onRestored: (result) {
              widget.onBackupRestored?.call(result);
              unawaited(_loadAiSettings());
            },
          ),
          final idx when idx == _networkCategory => _network(),
          final idx when idx == _networkCategory + 1 => _about(),
          _ => AkPanel(
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (var i = 0; i < categories.length; i++) ...[
                  if (i > 0) const AkDivider(),
                  AkListItem(
                    leading: Icon(categories[i].$1, size: 19, color: c.fgMuted),
                    title: Text(categories[i].$2),
                    subtitle: Text(categories[i].$3),
                    trailing: Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: c.fgMuted,
                    ),
                    onTap: () => _openCategory(i),
                  ),
                ],
              ],
            ),
          ),
        };
        final depth = _category == null
            ? 0
            : (activeEditorSubpage == null ? 1 : 2);
        return AkPageTransition(
          transitionKey: (_category, activeEditorSubpage),
          depth: depth,
          child: Column(
            children: [
              AkPageHeader(
                key: const Key('settings-header'),
                maxWidth: 900,
                title: headerTitle,
                subtitle: headerSubtitle,
                leading: _category == null
                    ? null
                    : AkIconButton(
                        tooltip: activeEditorSubpage == null
                            ? '返回设置分类'
                            : '返回创作设置',
                        size: AkControlSize.sm,
                        onPressed: _popSettingsPage,
                        icon: Icons.arrow_back,
                      ),
              ),
              Expanded(
                child: SingleChildScrollView(
                  key: PageStorageKey(
                    'settings-${_category ?? 'root'}-${activeEditorSubpage?.name ?? 'main'}',
                  ),
                  padding: EdgeInsets.fromLTRB(
                    20,
                    20,
                    20,
                    20 + MediaQuery.paddingOf(context).bottom,
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 860),
                      child: content,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Future<void> _loadAiSettings() async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    try {
      final settings = await repo.loadSettings();
      final statuses = await repo.readProviderKeyStatuses();
      final chatKey = await repo.readChatApiKey();
      final imageKey = await repo.readImageApiKey();
      if (!mounted) return;
      setState(() {
        _aiSettings = settings;
        _providerKeyStatuses = statuses;
        _chatKeyConfigured = settings.chat.effectiveProviders.isEmpty
            ? chatKey.trim().isNotEmpty
            : (statuses[settings.chat.activeProvider.id] ?? false);
        _imageKeyConfigured = imageKey.trim().isNotEmpty;
        final cachedModel = settings.chat.capabilityCache?.modelId ?? '';
        if (_chatModelCandidates.isEmpty && cachedModel.isNotEmpty) {
          _chatModelCandidates = [cachedModel];
        }
      });
    } catch (_) {
      // 设置读取失败时保留默认值，避免阻塞设置页其它分类。
    }
  }

  void _onMcpHostChanged() {
    if (mounted) setState(() {});
  }

  void _showAiNotice(String text, AkNoticeTone tone) {
    if (!mounted) return;
    setState(() {
      _aiNotice = text;
      _aiNoticeTone = tone;
    });
  }

  String _redactSensitive(String raw, {String? apiKey}) {
    var text = raw;
    final key = apiKey?.trim() ?? '';
    if (key.isNotEmpty) text = text.replaceAll(key, '***');
    text = text.replaceAll(RegExp(r'sk-[A-Za-z0-9_-]{6,}'), '***');
    return text.length > 160 ? '${text.substring(0, 160)}…' : text;
  }

  String _comparableImageBaseUrl(AiImageConfig config) {
    final trimmed = config.baseUrl.trim();
    if (trimmed.isEmpty) return '';
    final normalized = AiEndpointValidator.normalizeImageBaseUrl(
      trimmed,
      allowLanHttp: config.allowLanHttp,
    );
    if (normalized.isValid) return normalized.baseUrl;
    var value = trimmed;
    while (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    return value;
  }

  void _handleAiSettingsChanged(AiSettings next) {
    final imageUrlChanged =
        _comparableImageBaseUrl(_aiSettings.image) !=
        _comparableImageBaseUrl(next.image);
    setState(() {
      _aiSettings = next;
      if (imageUrlChanged) {
        _imageModelCandidates = const [];
        _imageDiscoveredModels = const [];
      }
    });
    _aiSaveQueue = _aiSaveQueue.then((_) async {
      final repo = widget.aiSettingsRepository;
      if (repo == null) return;
      try {
        final current = repo.current;
        if (current.mcp != next.mcp) await repo.saveMcpConfig(next.mcp);
        // 供应商列表的增删改由专属回调即时落盘，这里只同步启用开关，避免覆盖并发保存。
        if (current.chat.enabled != next.chat.enabled) {
          await repo.saveChatConfig(
            current.chat.copyWith(enabled: next.chat.enabled),
          );
        }
        if (current.image != next.image) {
          await repo.saveImageConfig(next.image);
        }
      } catch (_) {
        // 单项保存失败不影响后续面板操作，测试并保存时会重新持久化。
      }
    });
  }

  Future<void> _refreshAiProviderState() async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    final settings = repo.current;
    final statuses = await repo.readProviderKeyStatuses();
    if (!mounted) return;
    setState(() {
      _aiSettings = settings;
      _providerKeyStatuses = statuses;
      _chatKeyConfigured =
          statuses[settings.chat.activeProvider.id] ?? false;
    });
  }

  String _safeProviderError(
    Object error,
    String apiKey,
    ChatApiProtocol protocol,
  ) => sanitizeAiText(error.toString(), apiKey, protocol: protocol);

  Future<bool> _handleSaveChatProvider(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool clearApiKey = false,
    bool setActive = false,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return false;
    await _aiSaveQueue;
    final suppliedKey = apiKey?.trim() ?? '';
    final keyForRedaction = clearApiKey ? '' : suppliedKey;
    try {
      await repo.saveChatProvider(
        provider,
        newApiKey: keyForRedaction.isEmpty ? null : keyForRedaction,
        clearApiKey: clearApiKey,
        setActive: setActive,
      );
      await _refreshAiProviderState();
      _showAiNotice(
        '已保存供应商「${provider.displayName}」。',
        AkNoticeTone.success,
      );
      return true;
    } catch (error) {
      _showAiNotice(
        '保存供应商失败：${_safeProviderError(error, keyForRedaction, provider.protocol)}',
        AkNoticeTone.danger,
      );
      return false;
    }
  }

  Future<void> _handleDeleteChatProvider(String providerId) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    await _aiSaveQueue;
    try {
      await repo.deleteChatProvider(providerId);
      await _refreshAiProviderState();
      _showAiNotice('已删除供应商及其独立密钥。', AkNoticeTone.info);
    } catch (error) {
      _showAiNotice(
        '删除供应商失败：${_safeProviderError(error, '', ChatApiProtocol.openaiCompletions)}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<void> _handleActivateChatProvider(
    String providerId, {
    String? modelId,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    await _aiSaveQueue;
    try {
      await repo.setActiveChatProvider(providerId, modelId: modelId);
      await _refreshAiProviderState();
      final active = _aiSettings.chat.activeProvider;
      _showAiNotice(
        '已切换到「${active.displayName}」。',
        AkNoticeTone.success,
      );
    } catch (error) {
      _showAiNotice(
        '切换供应商失败：${_safeProviderError(error, '', ChatApiProtocol.openaiCompletions)}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<String> _readProviderKeyForRequest(
    AiSettingsRepository repo,
    AiChatProviderProfile provider, {
    String suppliedKey = '',
  }) async {
    final supplied = suppliedKey.trim();
    if (supplied.isNotEmpty) return supplied;
    final persisted = repo.current.chat.providerById(provider.id);
    if (persisted == null) return '';
    // 地址变化时尚未保存的新地址绝不能收到旧地址绑定的密钥。
    if (persisted.baseUrl.trim() != provider.baseUrl.trim()) return '';
    try {
      return (await repo.readProviderApiKey(provider.id)).trim();
    } catch (_) {
      return '';
    }
  }

  Future<List<DiscoveredModelInfo>?> _handleFetchProviderModels(
    AiChatProviderProfile provider, {
    String? apiKey,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return null;
    await _aiSaveQueue;
    final suppliedKey = apiKey?.trim() ?? '';
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      provider.baseUrl.trim(),
      protocol: provider.protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    if (!validation.isValid) {
      _showAiNotice(
        '无法获取模型：${validation.error ?? '请先填写有效的服务地址'}。',
        AkNoticeTone.warning,
      );
      return null;
    }
    final normalized = provider.copyWith(baseUrl: validation.baseUrl);
    final key = await _readProviderKeyForRequest(
      repo,
      normalized,
      suppliedKey: suppliedKey,
    );
    final adapter =
        widget.chatModelAdapter ?? const DartanticChatModelAdapter();
    try {
      final discovery = await adapter.discoverModels(
        config: AiChatConfig(
          enabled: true,
          activeProviderId: normalized.id,
          providers: [normalized],
        ),
        apiKey: key,
      );
      if (discovery.listUnavailable) {
        _showAiNotice(
          sanitizeAiText(
            discovery.diagnosticMessage ?? '服务未提供模型列表接口，请手动填写模型 ID。',
            key,
            protocol: provider.protocol,
          ),
          AkNoticeTone.warning,
        );
        return null;
      }
      if (discovery.candidates.isEmpty) {
        _showAiNotice(
          sanitizeAiText(
            discovery.diagnosticMessage ?? '服务返回的模型列表为空，请手动填写模型 ID。',
            key,
            protocol: provider.protocol,
          ),
          AkNoticeTone.warning,
        );
        return null;
      }
      final infos = discovery.modelInfos.isNotEmpty
          ? discovery.modelInfos
          : [
              for (final id in discovery.candidates) DiscoveredModelInfo(id: id),
            ];
      if (mounted) {
        setState(() {
          _chatModelCandidates = discovery.candidates;
          _chatDiscoveredModels = infos;
        });
      }
      _showAiNotice('已获取 ${infos.length} 个模型，请选择要加入配置的模型。', AkNoticeTone.success);
      return infos;
    } catch (error) {
      _showAiNotice(
        '获取模型列表失败：${_safeProviderError(error, key, provider.protocol)}',
        AkNoticeTone.danger,
      );
      return null;
    }
  }

  Future<CapabilityProbeResult?> _handleTestChatProvider(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool saveOnPass = false,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return null;
    await _aiSaveQueue;
    final supplied = apiKey?.trim();
    final clearKey = saveOnPass && apiKey != null && supplied!.isEmpty;
    final suppliedKey = supplied ?? '';
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      provider.baseUrl.trim(),
      protocol: provider.protocol,
      allowLanHttp: provider.allowLanHttp,
      compat: provider.compat,
    );
    final redactionKey = suppliedKey;
    if (!validation.isValid) {
      final message = sanitizeAiText(
        validation.error ?? '服务地址无效',
        redactionKey,
        protocol: provider.protocol,
      );
      _showAiNotice(message, AkNoticeTone.warning);
      return null;
    }
    final normalized = provider.copyWith(baseUrl: validation.baseUrl);
    final previousProvider = repo.current.chat.providerById(provider.id);
    var previousKey = '';
    if (saveOnPass) {
      try {
        previousKey = previousProvider == null
            ? ''
            : await repo.readProviderApiKey(provider.id);
        // 先保存再重新读取密钥：若 URL 变化且未传新密钥，仓储层会解绑旧密钥，
        // 从而保证旧密钥绝不会被发送到新地址。
        await repo.saveChatProvider(
          normalized,
          newApiKey: suppliedKey.isEmpty ? null : suppliedKey,
          clearApiKey: clearKey,
          setActive: false,
        );
      } catch (error) {
        _showAiNotice(
          '保存供应商失败：${_safeProviderError(error, suppliedKey, provider.protocol)}',
          AkNoticeTone.danger,
        );
        return null;
      }
    }
    String key;
    if (saveOnPass) {
      try {
        key = (await repo.readProviderApiKey(provider.id)).trim();
      } catch (_) {
        key = suppliedKey;
      }
    } else {
      key = await _readProviderKeyForRequest(
        repo,
        normalized,
        suppliedKey: suppliedKey,
      );
    }
    final adapter =
        widget.chatModelAdapter ?? const DartanticChatModelAdapter();
    final config = AiChatConfig(
      enabled: true,
      activeProviderId: normalized.id,
      providers: [normalized],
    );
    try {
      var modelId = normalized.activeModelId.trim();
      if (modelId.isEmpty) {
        final discovery = await adapter.discoverModels(
          config: config,
          apiKey: key,
        );
        modelId = (discovery.selectedModel ??
                (discovery.candidates.isEmpty ? '' : discovery.candidates.first))
            .trim();
        if (modelId.isEmpty) {
          final message = sanitizeAiText(
            discovery.diagnosticMessage ?? '未找到可用模型，请先填写模型 ID。',
            key,
            protocol: provider.protocol,
          );
          _showAiNotice(message, AkNoticeTone.warning);
          if (saveOnPass) {
            await _rollbackFailedProviderSave(
              repo,
              provider.id,
              previousProvider,
              previousKey,
            );
          }
          return null;
        }
      }
      final probe = await adapter.probeCapabilities(
        config: config,
        apiKey: key,
        modelId: modelId,
      );
      final resolvedModel = modelId.isNotEmpty ? modelId : probe.resolvedModel;
      final updated = normalized.copyWith(
        activeModelId: normalized.activeModelId.trim().isEmpty
            ? resolvedModel
            : normalized.activeModelId,
        capabilityCache: probe.toCapabilityCache(
          protocol: normalized.protocol,
        ),
        lastLatencyMs: probe.latencyMs,
      );
      if (saveOnPass) {
        if (probe.authOk) {
          await repo.saveChatProvider(updated, setActive: false);
          await _refreshAiProviderState();
          _showAiNotice(
            '连接测试通过，已保存供应商「${updated.displayName}」。',
            AkNoticeTone.success,
          );
        } else {
          await _rollbackFailedProviderSave(
            repo,
            provider.id,
            previousProvider,
            previousKey,
          );
          _showAiNotice(
            sanitizeAiText(
              probe.errorSummary ?? '连接测试未通过，已保留原配置。',
              key,
              protocol: provider.protocol,
            ),
            AkNoticeTone.danger,
          );
        }
        return probe;
      }
      await repo.saveChatProvider(updated, setActive: false);
      await _refreshAiProviderState();
      if (probe.authOk) {
        _showAiNotice(
          '「${updated.displayName}」连接测试通过（${probe.latencyMs ?? 0}ms）。',
          AkNoticeTone.success,
        );
      } else {
        _showAiNotice(
          '「${updated.displayName}」连接测试失败：${sanitizeAiText(probe.errorSummary ?? '鉴权未通过', key, protocol: provider.protocol)}',
          AkNoticeTone.warning,
        );
      }
      return probe;
    } catch (error) {
      final safeMessage = _safeProviderError(error, key, provider.protocol);
      if (saveOnPass) {
        await _rollbackFailedProviderSave(
          repo,
          provider.id,
          previousProvider,
          previousKey,
        );
      }
      _showAiNotice(
        '连接测试失败：$safeMessage',
        AkNoticeTone.danger,
      );
      return null;
    }
  }

  Future<void> _rollbackFailedProviderSave(
    AiSettingsRepository repo,
    String providerId,
    AiChatProviderProfile? previousProvider,
    String previousKey,
  ) async {
    try {
      if (previousProvider == null) {
        await repo.deleteChatProvider(providerId);
      } else {
        // 首次保存用于恢复旧 URL（仓储层在 URL 变化时会自动清空能力缓存），
        // 再保存一次让原能力缓存与延迟随配置一起恢复。
        await repo.saveChatProvider(previousProvider, setActive: false);
        await repo.saveChatProvider(previousProvider, setActive: false);
        if (previousKey.isNotEmpty) {
          await repo.writeProviderApiKey(providerId, previousKey);
        } else {
          await repo.deleteProviderApiKey(providerId);
        }
      }
      await _refreshAiProviderState();
    } catch (_) {
      // 回滚失败不掩盖原始探测错误，界面仍显示测试失败信息。
    }
  }

  Future<void> _clearChatApiKey() async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    try {
      await repo.saveChatConfig(_aiSettings.chat, clearApiKey: true);
      if (!mounted) return;
      setState(() => _chatKeyConfigured = false);
      _showAiNotice('已清除对话 API Key。', AkNoticeTone.info);
    } catch (error) {
      _showAiNotice(
        '清除对话 API Key 失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<void> _clearImageApiKey() async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    try {
      await repo.saveImageConfig(_aiSettings.image, clearApiKey: true);
      if (!mounted) return;
      setState(() => _imageKeyConfigured = false);
      _showAiNotice('已清除生图 API Key。', AkNoticeTone.info);
    } catch (error) {
      _showAiNotice(
        '清除生图 API Key 失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  AiChatConfig _updateActiveChatProvider(
    AiChatConfig chat,
    AiChatProviderProfile Function(AiChatProviderProfile provider) update,
  ) {
    final active = chat.activeProvider;
    if (chat.providers.isEmpty || active.id.isEmpty) return chat;
    return chat.copyWith(
      providers: [
        for (final provider in chat.providers)
          provider.id == active.id ? update(provider) : provider,
      ],
    );
  }

  Future<List<DiscoveredModelInfo>?> _handleFetchChatModels(
    AiSettings settings, {
    String? chatApiKey,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return null;
    final suppliedChatKey = chatApiKey?.trim() ?? '';
    final chatValidation = AiEndpointValidator.normalizeChatBaseUrl(
      settings.chat.baseUrl.trim(),
      allowLanHttp: settings.chat.allowLanHttp,
    );
    if (!chatValidation.isValid) {
      _showAiNotice(
        '无法获取模型：${chatValidation.error ?? '请先填写有效的对话服务地址'}。',
        AkNoticeTone.warning,
      );
      return null;
    }
    final normalizedChat = _updateActiveChatProvider(
      settings.chat,
      (provider) => provider.copyWith(baseUrl: chatValidation.baseUrl),
    );
    try {
      await repo.saveChatConfig(
        normalizedChat,
        newApiKey: suppliedChatKey.isEmpty ? null : suppliedChatKey,
      );
      final chatKey = suppliedChatKey.isNotEmpty
          ? suppliedChatKey
          : (await repo.readChatApiKey()).trim();
      if (!mounted) return null;
      setState(() {
        _chatKeyConfigured = chatKey.isNotEmpty;
        _aiSettings = _aiSettings.copyWith(chat: normalizedChat);
      });
      if (chatKey.isEmpty) {
        _showAiNotice('请先填写对话 API Key，再获取模型列表。', AkNoticeTone.warning);
        return null;
      }
      final adapter =
          widget.chatModelAdapter ?? const DartanticChatModelAdapter();
      final discovery = await adapter.discoverModels(
        config: normalizedChat,
        apiKey: chatKey,
      );
      if (!mounted) return null;
      if (discovery.listUnavailable) {
        _showAiNotice(
          discovery.diagnosticMessage ?? '服务未提供模型列表接口，请手动填写模型 ID。',
          AkNoticeTone.warning,
        );
        return null;
      }
      if (discovery.candidates.isEmpty) {
        _showAiNotice(
          discovery.diagnosticMessage ?? '服务返回的模型列表为空，请手动填写模型 ID。',
          AkNoticeTone.warning,
        );
        return null;
      }
      final infos = discovery.modelInfos.isNotEmpty
          ? discovery.modelInfos
          : [
              for (final id in discovery.candidates)
                DiscoveredModelInfo(id: id),
            ];
      setState(() {
        _chatModelCandidates = discovery.candidates;
        _chatDiscoveredModels = infos;
      });
      _showAiNotice('已获取 ${infos.length} 个模型，请选择要加入配置的模型。', AkNoticeTone.success);
      return infos;
    } catch (error) {
      _showAiNotice(
        '获取模型列表失败：${_redactSensitive(error.toString(), apiKey: suppliedChatKey)}',
        AkNoticeTone.danger,
      );
      return null;
    }
  }

  Future<List<DiscoveredModelInfo>?> _handleFetchImageModels(
    AiSettings settings, {
    String? imageApiKey,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return null;
    final suppliedImageKey = imageApiKey?.trim() ?? '';
    final imageValidation = AiEndpointValidator.normalizeImageBaseUrl(
      settings.image.baseUrl.trim(),
      allowLanHttp: settings.image.allowLanHttp,
    );
    if (!imageValidation.isValid) {
      _showAiNotice(
        '无法获取图片模型：${imageValidation.error ?? '请先填写有效的图片服务地址'}。',
        AkNoticeTone.warning,
      );
      return null;
    }
    final normalizedImage = settings.image.copyWith(
      baseUrl: imageValidation.baseUrl,
    );
    var resolvedImageKey = suppliedImageKey;
    try {
      // 先等待面板输入触发的异步保存结束，避免旧地址的密钥清理与本次写入竞态。
      await _aiSaveQueue;
      if (repo.current.image != normalizedImage ||
          suppliedImageKey.isNotEmpty) {
        await repo.saveImageConfig(
          normalizedImage,
          newApiKey: suppliedImageKey.isEmpty ? null : suppliedImageKey,
        );
      }
      resolvedImageKey = suppliedImageKey.isNotEmpty
          ? suppliedImageKey
          : (await repo.readImageApiKey()).trim();
      if (!mounted) return null;
      setState(() {
        _imageKeyConfigured = resolvedImageKey.isNotEmpty;
        _aiSettings = _aiSettings.copyWith(image: normalizedImage);
      });
      if (resolvedImageKey.isEmpty) {
        _showAiNotice('请先填写生图 API Key，再获取模型列表。', AkNoticeTone.warning);
        return null;
      }
      final service = widget.imageGenService ?? ImageGenService();
      final discovery = await service.discoverModels(
        config: normalizedImage,
        apiKey: resolvedImageKey,
      );
      if (!mounted) return null;
      if (discovery.listUnavailable) {
        _showAiNotice(
          discovery.diagnosticMessage ?? '服务未提供模型列表接口，请手动填写模型 ID。',
          AkNoticeTone.warning,
        );
        return null;
      }
      if (discovery.candidates.isEmpty) {
        _showAiNotice(
          discovery.diagnosticMessage ?? '服务返回的模型列表为空，请手动填写模型 ID。',
          AkNoticeTone.warning,
        );
        return null;
      }
      final infos = discovery.modelInfos.isNotEmpty
          ? discovery.modelInfos
          : [
              for (final id in discovery.candidates)
                DiscoveredModelInfo(id: id),
            ];
      setState(() {
        _imageModelCandidates = discovery.candidates;
        _imageDiscoveredModels = infos;
      });
      _showAiNotice(
        '已获取 ${infos.length} 个模型，请选择要使用的图片模型。',
        AkNoticeTone.success,
      );
      return infos;
    } catch (error) {
      _showAiNotice(
        '获取图片模型列表失败：${_redactSensitive(error.toString(), apiKey: resolvedImageKey)}',
        AkNoticeTone.danger,
      );
      return null;
    }
  }

  Future<void> _handleAiTestAndSave(
    AiSettings settings, {
    String? chatApiKey,
    String? imageApiKey,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    final suppliedChatKey = chatApiKey?.trim() ?? '';
    final suppliedImageKey = imageApiKey?.trim() ?? '';
    final chatValidation = AiEndpointValidator.normalizeChatBaseUrl(
      settings.chat.baseUrl.trim(),
      allowLanHttp: settings.chat.allowLanHttp,
    );
    final normalizedChat = _updateActiveChatProvider(
      settings.chat,
      (provider) => provider.copyWith(
        baseUrl: chatValidation.isValid
            ? chatValidation.baseUrl
            : provider.baseUrl.trim(),
      ),
    );
    try {
      if (repo.current.mcp != settings.mcp) {
        await repo.saveMcpConfig(settings.mcp);
      }
      final chatKey = suppliedChatKey.isNotEmpty
          ? suppliedChatKey
          : (await repo.readChatApiKey()).trim();
      final imageKey = suppliedImageKey.isNotEmpty
          ? suppliedImageKey
          : (await repo.readImageApiKey()).trim();
      await repo.saveChatConfig(
        normalizedChat,
        newApiKey: suppliedChatKey.isEmpty ? null : suppliedChatKey,
      );
      await repo.saveImageConfig(
        settings.image,
        newApiKey: suppliedImageKey.isEmpty ? null : suppliedImageKey,
      );
      if (!mounted) return;
      setState(() {
        _chatKeyConfigured = chatKey.isNotEmpty;
        _imageKeyConfigured = imageKey.isNotEmpty;
        _aiSettings = _aiSettings.copyWith(
          chat: normalizedChat,
          image: settings.image,
        );
      });
      if (chatKey.isEmpty) {
        _showAiNotice('请先填写对话 API Key，再测试连接。', AkNoticeTone.warning);
        return;
      }
      final adapter =
          widget.chatModelAdapter ?? const DartanticChatModelAdapter();
      ModelDiscoveryResult? discovery;
      try {
        discovery = await adapter.discoverModels(
          config: normalizedChat,
          apiKey: chatKey,
        );
      } catch (_) {
        // 模型列表发现失败不阻断后续能力探测。
      }
      final candidates = discovery?.candidates ?? const <String>[];
      final discoveredInfos = discovery?.modelInfos ?? const <DiscoveredModelInfo>[];
      final configuredModel = settings.chat.modelId.trim();
      final resolvedModel = configuredModel.isNotEmpty
          ? configuredModel
          : (discovery?.selectedModel ??
                (candidates.isNotEmpty ? candidates.first : ''));
      if (resolvedModel.isEmpty) {
        _showAiNotice('未能确定对话模型，请填写模型名称后重试。', AkNoticeTone.warning);
        return;
      }
      CapabilityProbeResult probe;
      try {
        probe = await adapter.probeCapabilities(
          config: normalizedChat,
          apiKey: chatKey,
          modelId: resolvedModel,
        );
      } catch (error) {
        _showAiNotice(
          '对话连接测试失败：${_redactSensitive(error.toString(), apiKey: chatKey)}',
          AkNoticeTone.danger,
        );
        return;
      }
      final updatedChat = _updateActiveChatProvider(
        normalizedChat,
        (provider) => provider.copyWith(
          activeModelId: resolvedModel,
          capabilityCache: probe.toCapabilityCache(),
        ),
      );
      await repo.saveChatConfig(updatedChat);
      if (!mounted) return;
      setState(() {
        _aiSettings = _aiSettings.copyWith(chat: updatedChat);
        _chatModelCandidates = candidates.isEmpty
            ? <String>[resolvedModel]
            : candidates;
        if (discoveredInfos.isNotEmpty) {
          _chatDiscoveredModels = discoveredInfos;
        } else if (candidates.isNotEmpty) {
          _chatDiscoveredModels = [
            for (final id in candidates) DiscoveredModelInfo(id: id),
          ];
        }
      });
      if (probe.authOk) {
        _showAiNotice(
          probe.toolsOk ? '对话配置已保存并测试通过（支持工具调用）。' : '对话配置已保存并测试通过。',
          AkNoticeTone.success,
        );
      } else {
        final detail = probe.errorSummary == null
            ? ''
            : '：${_redactSensitive(probe.errorSummary!, apiKey: chatKey)}';
        _showAiNotice('对话配置已保存，但测试未通过$detail。', AkNoticeTone.danger);
      }
    } catch (error) {
      _showAiNotice(
        '保存对话配置失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<void> _handleAiGenerateTestImage(
    AiSettings settings, {
    String? imageApiKey,
  }) async {
    final repo = widget.aiSettingsRepository;
    if (repo == null) return;
    final suppliedKey = imageApiKey?.trim() ?? '';
    try {
      if (repo.current.mcp != settings.mcp) {
        await repo.saveMcpConfig(settings.mcp);
      }
      await repo.saveImageConfig(
        settings.image,
        newApiKey: suppliedKey.isEmpty ? null : suppliedKey,
      );
      final key = suppliedKey.isNotEmpty
          ? suppliedKey
          : (await repo.readImageApiKey()).trim();
      if (!mounted) return;
      setState(() {
        _imageKeyConfigured = key.isNotEmpty;
        _aiSettings = _aiSettings.copyWith(
          image: settings.image,
        );
      });
      if (key.isEmpty) {
        _showAiNotice('请先填写生图 API Key，再生成测试图片。', AkNoticeTone.warning);
        return;
      }
      final service = widget.imageGenService ?? ImageGenService();
      final current = repo.current;
      final configVersion = current.configVersion;
      final proposal = await service.createProposal(
        sessionId: 'settings_test',
        projectRevision: 0,
        configVersion: configVersion,
        targetBeatRef: 'settings-test',
        usage: ImageUsageKind.background,
        prompt: '一张简洁的测试图片：纯色背景上放置一个几何图形，用于验证图片生成接口连通性。',
        size: '1024x1024',
        count: 1,
        imageConfig: current.image,
      );
      final result = await service.confirmAndGenerate(
        proposalId: proposal.proposalId,
        confirmationFingerprint: proposal.confirmationFingerprint,
        requestId: 'req_settings_${DateTime.now().microsecondsSinceEpoch}',
        currentSessionId: 'settings_test',
        currentProjectRevision: 0,
        currentConfigVersion: configVersion,
        imageConfig: current.image,
        imageApiKey: key,
      );
      if (!mounted) return;
      if (result.success) {
        final verifiedImage = current.image.copyWith(
          status: ImageServiceStatus.verified,
        );
        await repo.saveImageConfig(verifiedImage);
        if (!mounted) return;
        setState(() {
          _aiSettings = _aiSettings.copyWith(image: verifiedImage);
        });
        _showAiNotice(
          '测试图片已生成（${result.images.length} 张）。',
          AkNoticeTone.success,
        );
      } else {
        final unavailableImage = current.image.copyWith(
          status: ImageServiceStatus.unavailable,
        );
        await repo.saveImageConfig(unavailableImage);
        if (!mounted) return;
        setState(() {
          _aiSettings = _aiSettings.copyWith(image: unavailableImage);
        });
        final message = result.failure?.sanitizedMessage ?? '生图请求被拒绝。';
        _showAiNotice(
          '生图测试失败：${_redactSensitive(message, apiKey: key)}',
          AkNoticeTone.danger,
        );
      }
    } catch (error) {
      _showAiNotice(
        '生图测试失败：${_redactSensitive(error.toString(), apiKey: suppliedKey)}',
        AkNoticeTone.danger,
      );
    }
  }

  McpPanelStatus _mcpPanelStatus(McpIpcHost? host) {
    if (!_aiSettings.mcp.enabled) return McpPanelStatus.notEnabled;
    if (host != null && host.activeSessions.isNotEmpty) {
      return McpPanelStatus.projectAuthorized;
    }
    if (host != null && host.clients.any((client) => client.isActive)) {
      return McpPanelStatus.clientConnected;
    }
    return McpPanelStatus.enabled;
  }

  String _resolveMcpExecutablePath() {
    final override = widget.mcpExecutablePath;
    if (override != null && override.trim().isNotEmpty) return override;
    final exe = Platform.resolvedExecutable;
    final dir = File(exe).parent.path;
    final sep = Platform.pathSeparator;
    if (Platform.isWindows) return '$dir${sep}arkarchive-mcp.exe';
    if (Platform.isLinux && exe.contains('/tmp/.mount_')) {
      return '/opt/arknights-story-player/arkarchive-mcp';
    }
    return '$dir${sep}arkarchive-mcp';
  }

  McpConfigView? _mcpConfigView(McpIpcHost? host) {
    if (!widget.isDesktop) return null;
    final executable = _resolveMcpExecutablePath();
    final socket = host?.socketPath ?? '';
    final token = host?.auth.pairingToken;
    final config = <String, Object?>{
      'mcpServers': {
        'arkarchive': {
          'command': executable,
          'args': <String>[],
          'env': <String, Object?>{
            if (socket.isNotEmpty) 'ARKARCHIVE_MCP_SOCKET': socket,
            if (token != null && token.isNotEmpty)
              'ARKARCHIVE_MCP_TOKEN': token,
          },
        },
      },
    };
    return McpConfigView(
      executablePath: executable,
      stdioConfigJson: const JsonEncoder.withIndent('  ').convert(config),
      pairingTokenLabel: token,
    );
  }

  List<McpClientView> _mcpClientViews(McpIpcHost? host) {
    if (host == null) return const [];
    return host.clients
        .where((client) => client.isActive)
        .map((client) {
          final time = client.connectedAt.toLocal();
          final label =
              '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
          return McpClientView(
            id: client.clientId,
            name: client.clientName,
            connectedAtLabel: label,
          );
        })
        .toList(growable: false);
  }

  List<McpSessionView> _mcpSessionViews(McpIpcHost? host) {
    if (host == null) return const [];
    final clientNames = {
      for (final client in host.clients) client.clientId: client.clientName,
    };
    return host.activeSessions
        .map((grant) {
          return McpSessionView(
            id: grant.sessionId,
            clientName: clientNames[grant.clientId] ?? '外部客户端',
            permissionLevel: grant.writable
                ? SessionPermissionLevel.readWrite
                : SessionPermissionLevel.readOnly,
            scopeLabel: grant.readScope.wholeProject ? '全部作品' : '限定范围',
            importDirCount: grant.allowedImportDirs.length,
            allowImageReturn: grant.allowImageReturn,
          );
        })
        .toList(growable: false);
  }

  Future<void> _handleMcpEnabledChanged(bool enabled) async {
    final repo = widget.aiSettingsRepository;
    if (repo != null) {
      try {
        await repo.saveMcpConfig(repo.current.mcp.copyWith(enabled: enabled));
      } catch (_) {
        // 保存失败仍允许本次启停，后续操作会再次持久化。
      }
    }
    if (!mounted) return;
    setState(() {
      _aiSettings = _aiSettings.copyWith(
        mcp: _aiSettings.mcp.copyWith(enabled: enabled),
      );
    });
    final callback = widget.onMcpEnabledChanged;
    if (callback != null) {
      callback(enabled);
      return;
    }
    final host = widget.mcpIpcHost;
    if (host == null) return;
    try {
      if (enabled) {
        await host.start();
      } else {
        await host.stop();
      }
    } catch (error) {
      _showAiNotice(
        'MCP 服务${enabled ? '启动' : '停止'}失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
    if (mounted) setState(() {});
  }

  void _handleCopyMcpConfig(String json) {
    unawaited(
      Clipboard.setData(ClipboardData(text: json)).then(
        (_) => _showAiNotice('MCP 配置已复制到剪贴板。', AkNoticeTone.success),
        onError: (Object _) =>
            _showAiNotice('复制 MCP 配置失败。', AkNoticeTone.danger),
      ),
    );
  }

  void _handleRefreshMcpToken() {
    final host = widget.mcpIpcHost;
    if (host == null) return;
    try {
      host.rotatePairingToken();
      setState(() {});
      _showAiNotice('已刷新短期配对令牌。', AkNoticeTone.info);
    } catch (error) {
      _showAiNotice(
        '刷新配对令牌失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<void> _handleTakeOverMcpSession(String sessionId) async {
    final host = widget.mcpIpcHost;
    if (host == null) return;
    final session = host.auth.session(sessionId);
    if (session == null) return;
    try {
      await host.takeoverProject(session.projectId);
      if (!mounted) return;
      setState(() {});
      _showAiNotice('已撤销该会话的写入权限并停止接管。', AkNoticeTone.success);
    } catch (error) {
      _showAiNotice(
        '停止接管失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  Future<void> _handleRevokeMcpSession(String sessionId) async {
    final host = widget.mcpIpcHost;
    if (host == null) return;
    try {
      await host.revokeSession(sessionId);
      if (!mounted) return;
      setState(() {});
      _showAiNotice('已撤销该 MCP 会话。', AkNoticeTone.success);
    } catch (error) {
      _showAiNotice(
        '撤销会话失败：${_redactSensitive(error.toString())}',
        AkNoticeTone.danger,
      );
    }
  }

  void _handleMcpSessionImageReturnChanged(String sessionId, bool allow) {
    final host = widget.mcpIpcHost;
    if (host == null) return;
    host.setSessionAllowImageReturn(sessionId, allow);
    setState(() {});
  }

  Widget _section(List<Widget> children) => AkPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );

  Widget _labelWithHelp(
    AkSemantic c,
    String title, {
    String? help,
    Key? helpKey,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          title,
          style: TextStyle(fontSize: AkTypography.md, color: c.fg),
        ),
      ),
      if (help != null && help.isNotEmpty) ...[
        const SizedBox(width: 4),
        AkHelpTip(key: helpKey, title: title, message: help),
      ],
    ],
  );

  Widget _selectRow<T>({
    required AkSemantic c,
    required String title,
    String? help,
    Key? helpKey,
    required Key selectKey,
    required T value,
    required List<AkMenuEntry<T>> items,
    required ValueChanged<T> onChanged,
  }) {
    final label = _labelWithHelp(c, title, help: help, helpKey: helpKey);
    final select = AkSelect<T>(
      key: selectKey,
      value: value,
      expand: true,
      mobileSheetTitle: title,
      items: items,
      onChanged: (next) {
        if (next != null) onChanged(next);
      },
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 520) {
          return Row(
            children: [
              Expanded(child: label),
              const SizedBox(width: 12),
              SizedBox(width: 210, child: select),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            label,
            const SizedBox(height: 8),
            select,
          ],
        );
      },
    );
  }

  Widget _switchRow({
    required AkSemantic c,
    required Key key,
    required String title,
    String? help,
    Key? helpKey,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => AkListItem(
    key: key,
    padding: EdgeInsets.zero,
    title: _labelWithHelp(c, title, help: help, helpKey: helpKey),
    trailing: AkSwitch(
      value: value,
      semanticLabel: title,
      onChanged: onChanged,
    ),
    onTap: () => onChanged(!value),
  );

  Widget _playback() {
    final c = AkControlTheme.colorsOf(context);
    final effectiveName = _settings.effectiveDoctorName;
    final hasCustomName = _settings.doctorName.isNotEmpty;
    return _section([
      _switchRow(
        c: c,
        key: const ValueKey('setting-light-theme'),
        title: '明亮色主题',
        help: '关闭时使用方舟风格暗色主题。',
        value: _settings.lightTheme,
        onChanged: (value) =>
            _changeSettings(_settings.copyWith(lightTheme: value)),
      ),
      const AkDivider(spacing: 12),
      _selectRow<StoryOpenMode>(
        c: c,
        title: '剧情默认打开模式',
        help: '点击剧情幕次时默认以剧场动画播放或剧本纯文本阅读打开；随时可在更多菜单或阅读器中互相切换。',
        selectKey: const ValueKey('setting-story-open-mode'),
        value: _settings.storyOpenMode,
        items: const [
          AkMenuEntry(value: StoryOpenMode.theater, label: '剧场播放'),
          AkMenuEntry(value: StoryOpenMode.script, label: '剧本阅读'),
        ],
        onChanged: (value) =>
            _changeSettings(_settings.copyWith(storyOpenMode: value)),
      ),
      const AkDivider(spacing: 12),
      Row(
        children: [
          Expanded(
            child: _labelWithHelp(
              c,
              '博士称呼',
              help:
                  '替换剧情对白中的博士代称（留空默认显示「博士」，最多 ${PlaybackSettings.maxDoctorNameLength} 字）。',
            ),
          ),
          if (hasCustomName) ...[
            const SizedBox(width: 8),
            AkButton(
              key: const ValueKey('setting-doctor-name-reset'),
              variant: AkButtonVariant.ghost,
              size: AkControlSize.xs,
              onPressed: () {
                _doctorNameCtrl.clear();
                _changeSettings(_settings.copyWith(doctorName: ''));
              },
              label: '恢复默认',
            ),
          ],
        ],
      ),
      const SizedBox(height: 8),
      AkInput(
        key: const ValueKey('setting-doctor-name'),
        controller: _doctorNameCtrl,
        focusNode: _doctorNameFocus,
        hintText: PlaybackSettings.defaultDoctorName,
        onChanged: (value) {
          final sanitized = PlaybackSettings.sanitizeDoctorName(value);
          if (sanitized != _settings.doctorName) {
            _changeSettings(_settings.copyWith(doctorName: sanitized));
          }
        },
        onSubmitted: (_) => _normalizeDoctorNameInput(),
      ),
      const SizedBox(height: 6),
      Text(
        '效果预览：欢迎回来，$effectiveName。',
        key: const ValueKey('setting-doctor-name-preview'),
        style: TextStyle(fontSize: AkTypography.sm, color: c.fgSecondary),
      ),
      const AkDivider(spacing: 12),
      _slider(
        '主音量',
        _settings.master * 100,
        0,
        100,
        '${(_settings.master * 100).round()}%',
        (v) => _changeSettings(_settings.copyWith(master: v / 100)),
        divisions: 100,
      ),
      _slider(
        '背景音乐 BGM',
        _settings.bgm * 100,
        0,
        100,
        '${(_settings.bgm * 100).round()}%',
        (v) => _changeSettings(_settings.copyWith(bgm: v / 100)),
        divisions: 100,
      ),
      _slider(
        '音效与环境 SFX',
        _settings.sfx * 100,
        0,
        100,
        '${(_settings.sfx * 100).round()}%',
        (v) => _changeSettings(_settings.copyWith(sfx: v / 100)),
        divisions: 100,
      ),
      const AkDivider(spacing: 10),
      _slider(
        '自动播放等待',
        _settings.autoDelay,
        1,
        5,
        '${_settings.autoDelay.round()} 秒',
        (v) => _changeSettings(_settings.copyWith(autoDelay: v)),
        divisions: 4,
      ),
      _slider(
        '逐字出字间隔',
        _settings.typingMs,
        10,
        80,
        '${_settings.typingMs.round()} ms',
        (v) => _changeSettings(_settings.copyWith(typingMs: v)),
        divisions: 14,
      ),
    ]);
  }

  String _chatSummary() {
    final chat = _aiSettings.chat;
    if (!chat.enabled) return '已关闭';
    final providers = chat.effectiveProviders;
    if (providers.isEmpty) return '未添加供应商';
    final active = chat.activeProvider;
    final profile = active.activeModelProfile;
    final ctx = profile == null
        ? null
        : AiModelProfile.formatContextWindowTokens(
            profile.effectiveContextWindowTokens,
          );
    return ctx == null
        ? '已启用 · ${active.displayName}'
        : '已启用 · ${active.displayName} · $ctx';
  }

  String _imageSummary() {
    final image = _aiSettings.image;
    if (!image.enabled) return '未启用';
    final status = switch (image.status) {
      ImageServiceStatus.unconfigured => '未配置',
      ImageServiceStatus.configured => '已配置',
      ImageServiceStatus.verified => '已验证生成',
      ImageServiceStatus.unavailable => '不可用',
    };
    final model = image.modelId.trim();
    return model.isEmpty ? status : '$model · $status';
  }

  Widget _editor() {
    final c = AkControlTheme.colorsOf(context);
    final hasDraftInfo =
        widget.editorDraftBytes != null ||
        (widget.isDesktop && widget.editorDraftLocation != null);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AkPanel(
          title: '编辑器偏好',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _selectRow<EditorPreviewRange>(
                c: c,
                title: '默认全屏试播范围',
                help: '决定创作页点击「全屏试播」时的默认起点与终点；音量与打字速度跟随「基础设置」。',
                selectKey: const ValueKey('setting-editor-preview-range'),
                value: _settings.editorPreviewRange,
                items: const [
                  AkMenuEntry(
                    value: EditorPreviewRange.beat,
                    label: '仅当前分镜',
                  ),
                  AkMenuEntry(
                    value: EditorPreviewRange.fromBeat,
                    label: '从当前分镜开始',
                  ),
                  AkMenuEntry(
                    value: EditorPreviewRange.full,
                    label: '从头播放',
                  ),
                ],
                onChanged: (value) => _changeSettings(
                  _settings.copyWith(editorPreviewRange: value),
                ),
              ),
              const AkDivider(spacing: 12),
              _selectRow<EditorInheritedDragAction>(
                c: c,
                title: '拖动继承对象时的行为',
                help: '在舞台上拖动继承自前序分镜的背景、立绘或 CG 时的默认处理方式。',
                selectKey: const ValueKey('setting-editor-inherited-drag'),
                value: _settings.editorInheritedDragAction,
                items: const [
                  AkMenuEntry(
                    value: EditorInheritedDragAction.ask,
                    label: '每次询问',
                  ),
                  AkMenuEntry(
                    value: EditorInheritedDragAction.override,
                    label: '自动插入覆盖',
                  ),
                  AkMenuEntry(
                    value: EditorInheritedDragAction.gotoSource,
                    label: '跳到来源',
                  ),
                ],
                onChanged: (value) => _changeSettings(
                  _settings.copyWith(editorInheritedDragAction: value),
                ),
              ),
              const AkDivider(spacing: 10),
              _switchRow(
                c: c,
                key: const ValueKey('setting-editor-stage-snap'),
                title: '舞台拖动吸附对齐',
                help: '拖动立绘、背景与文字时自动吸附到参考线与对齐位置（桌面端按住 Alt 可临时关闭）。',
                value: _settings.editorStageSnap,
                onChanged: (value) =>
                    _changeSettings(_settings.copyWith(editorStageSnap: value)),
              ),
              const AkDivider(spacing: 6),
              _switchRow(
                c: c,
                key: const ValueKey('setting-editor-expand-advanced'),
                title: '默认展开指令高级参数',
                help: '开启后，属性检查器默认展开「高级」字段分组。',
                value: _settings.editorExpandAdvanced,
                onChanged: (value) => _changeSettings(
                  _settings.copyWith(editorExpandAdvanced: value),
                ),
              ),
              const AkDivider(spacing: 6),
              _switchRow(
                c: c,
                key: const ValueKey('setting-editor-export-embed-prts'),
                title: '导出作品默认打包 PRTS 素材',
                help: '导出 .json 作品时默认勾选内嵌引用的官方素材，导出弹窗内仍可临时切换。',
                value: _settings.editorExportEmbedPrts,
                onChanged: (value) => _changeSettings(
                  _settings.copyWith(editorExportEmbedPrts: value),
                ),
              ),
            ],
          ),
        ),
        if (widget.aiSettingsRepository != null) ...[
          const SizedBox(height: 12),
          AkPanel(
            title: 'AI 与扩展',
            titleTrailing: const AkHelpTip(
              title: '剧情助手',
              message: '配置内置剧情助手的对话模型、图片生成服务与桌面端外部 Agent（MCP）。',
            ),
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                AkListItem(
                  key: const ValueKey('editor-subpage-chat'),
                  leading: Icon(
                    Icons.forum_outlined,
                    size: 19,
                    color: c.fgMuted,
                  ),
                  title: const Text('对话模型'),
                  subtitle: Text(_chatSummary()),
                  trailing: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: c.fgMuted,
                  ),
                  onTap: () => _openEditorSubpage(_EditorSubpage.chat),
                ),
                const AkDivider(),
                AkListItem(
                  key: const ValueKey('editor-subpage-image'),
                  leading: Icon(
                    Icons.image_outlined,
                    size: 19,
                    color: c.fgMuted,
                  ),
                  title: const Text('图片生成'),
                  subtitle: Text(_imageSummary()),
                  trailing: Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: c.fgMuted,
                  ),
                  onTap: () => _openEditorSubpage(_EditorSubpage.image),
                ),
                if (widget.isDesktop) ...[
                  const AkDivider(),
                  AkListItem(
                    key: const ValueKey('editor-subpage-mcp'),
                    leading: Icon(
                      Icons.cable_outlined,
                      size: 19,
                      color: c.fgMuted,
                    ),
                    title: const Text('外部 Agent（MCP）'),
                    subtitle: Text(_mcpPanelStatus(widget.mcpIpcHost).label),
                    trailing: Icon(
                      Icons.chevron_right,
                      size: 18,
                      color: c.fgMuted,
                    ),
                    onTap: () => _openEditorSubpage(_EditorSubpage.mcp),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (hasDraftInfo) ...[
          const SizedBox(height: 12),
          AkPanel(
            title: '本地草稿',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.editorDraftBytes == null
                            ? '本地草稿占用：无法读取'
                            : '本地草稿占用：${(widget.editorDraftBytes! / 1048576).toStringAsFixed(1)} MB',
                        style: TextStyle(
                          fontSize: AkTypography.sm,
                          color: c.fgSecondary,
                        ),
                      ),
                    ),
                    if (widget.isDesktop &&
                        widget.onOpenEditorDraftDirectory != null) ...[
                      const SizedBox(width: 8),
                      AkButton(
                        key: const ValueKey('setting-open-editor-draft-dir'),
                        size: AkControlSize.sm,
                        onPressed: widget.onOpenEditorDraftDirectory,
                        icon: Icons.folder_open,
                        label: '打开草稿目录',
                      ),
                    ],
                  ],
                ),
                if (widget.isDesktop && widget.editorDraftLocation != null) ...[
                  const SizedBox(height: 6),
                  SelectableText(
                    widget.editorDraftLocation!,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _editorSubpageView(_EditorSubpage subpage) {
    final section = switch (subpage) {
      _EditorSubpage.chat => AiSettingsSection.chat,
      _EditorSubpage.image => AiSettingsSection.image,
      _EditorSubpage.mcp => AiSettingsSection.mcp,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_aiNotice != null) ...[
          AkNotice(text: _aiNotice!, tone: _aiNoticeTone),
          const SizedBox(height: 12),
        ],
        AiSettingsPanel(
          section: section,
          settings: _aiSettings,
          chatApiKeyConfigured: _chatKeyConfigured,
          imageApiKeyConfigured: _imageKeyConfigured,
          chatModelCandidates: _chatModelCandidates,
          chatDiscoveredModels: _chatDiscoveredModels,
          imageModelCandidates: _imageModelCandidates,
          imageDiscoveredModels: _imageDiscoveredModels,
          providerKeyStatuses: _providerKeyStatuses,
          onChanged: _handleAiSettingsChanged,
          onSaveChatProvider: _handleSaveChatProvider,
          onDeleteChatProvider: _handleDeleteChatProvider,
          onActivateChatProvider: _handleActivateChatProvider,
          onFetchProviderModels: _handleFetchProviderModels,
          onTestChatProvider: _handleTestChatProvider,
          onClearChatApiKey: () => unawaited(_clearChatApiKey()),
          onClearImageApiKey: () => unawaited(_clearImageApiKey()),
          onFetchChatModels: _handleFetchChatModels,
          onFetchImageModels: _handleFetchImageModels,
          onTestAndSave: _handleAiTestAndSave,
          onGenerateTestImage: _handleAiGenerateTestImage,
          isDesktop: widget.isDesktop,
          mcpStatus: _mcpPanelStatus(widget.mcpIpcHost),
          mcpConfig: _mcpConfigView(widget.mcpIpcHost),
          mcpClients: _mcpClientViews(widget.mcpIpcHost),
          mcpSessions: _mcpSessionViews(widget.mcpIpcHost),
          onMcpEnabledChanged: (enabled) =>
              unawaited(_handleMcpEnabledChanged(enabled)),
          onCopyMcpConfig: _handleCopyMcpConfig,
          onRefreshPairingToken: _handleRefreshMcpToken,
          onStopAndTakeOverSession: (sessionId) =>
              unawaited(_handleTakeOverMcpSession(sessionId)),
          onRevokeSession: (sessionId) =>
              unawaited(_handleRevokeMcpSession(sessionId)),
          onMcpSessionImageReturnChanged: _handleMcpSessionImageReturnChanged,
        ),
      ],
    );
  }

  Widget _storage(bool wide) {
    final c = AkControlTheme.colorsOf(context);
    return _section([
      if (widget.onOpenCache != null) ...[
        AkListItem(
          padding: EdgeInsets.zero,
          leading: const Icon(Icons.download_outlined),
          title: const Text('离线与缓存'),
          trailing: Icon(Icons.chevron_right, size: 18, color: c.fgMuted),
          onTap: widget.onOpenCache,
        ),
        const AkDivider(spacing: 10),
      ],
      if (widget.isMobile) ...[
        AkListItem.switchTile(
          key: const ValueKey('setting-移动数据缓存提示'),
          padding: EdgeInsets.zero,
          title: '移动数据缓存提示',
          subtitle: '关闭后，使用移动数据缓存前不再弹窗确认。',
          value: widget.mobileDataPrompt,
          onChanged: widget.onMobileDataPromptChanged,
        ),
        const AkDivider(spacing: 10),
      ],
      Text(
        widget.cacheBytes == null
            ? '缓存占用：无法读取'
            : '缓存占用：${(widget.cacheBytes! / 1048576).toStringAsFixed(1)} MB',
        style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
      ),
      if (widget.isDesktop) ...[
        const AkDivider(spacing: 10),
        Text(
          '本地媒体缓存目录',
          style: TextStyle(fontSize: AkTypography.md, color: c.fg),
        ),
        const SizedBox(height: 6),
        SelectableText(
          widget.cacheLocation ?? '无法读取',
          style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            AkButton(
              size: AkControlSize.sm,
              onPressed: widget.directoryBusy ? null : widget.onOpenDirectory,
              icon: Icons.folder_open,
              label: '打开目录',
            ),
            AkButton(
              size: AkControlSize.sm,
              onPressed: widget.directoryBusy ? null : widget.onMoveDirectory,
              icon: Icons.drive_file_move_outline,
              label: '更改目录',
            ),
          ],
        ),
        if (defaultTargetPlatform == TargetPlatform.windows) ...[
          const SizedBox(height: 6),
          Text(
            '路径不能包含中文：Windows 上中文路径会导致音频无法播放。',
            style: TextStyle(fontSize: AkTypography.sm, color: c.warning),
          ),
        ],
      ],
      const SizedBox(height: 8),
      _slider(
        '并发下载数',
        widget.concurrency.toDouble(),
        1,
        8,
        '${widget.concurrency.toDouble().round()}',
        widget.concurrencyBusy
            ? null
            : (value) => widget.onConcurrencyChanged(value.round()),
        divisions: 7,
      ),
      const SizedBox(height: 14),
      Align(
        alignment: Alignment.centerLeft,
        child: AkButton(
          variant: AkButtonVariant.danger,
          stripes: true,
          onPressed: widget.directoryBusy || widget.caching
              ? null
              : widget.onClearCache,
          icon: Icons.delete_outline,
          label: '清空素材缓存',
        ),
      ),
    ]);
  }

  Widget _network() => _section([
    _statusRow('剧情索引', 'torappu.prts.wiki', _indexStatus),
    const SizedBox(height: 14),
    _statusRow('素材分发节点', 'torappu.prts.wiki/assets', _assetStatus),
    const SizedBox(height: 14),
    Align(
      alignment: Alignment.centerLeft,
      child: AkButton(
        variant: AkButtonVariant.outline,
        onPressed: _checking || widget.probe == null ? null : _diagnose,
        icon: Icons.network_check,
        label: '重新检测',
      ),
    ),
  ]);

  // ------------------------------------------------------------
  // 关于：应用信息、检查与下载更新、链接与声明。
  // ------------------------------------------------------------

  Future<void> _checkUpdate() async {
    final update = widget.update;
    if (update == null || _updatePhase == _UpdatePhase.checking) return;
    setState(() => _updatePhase = _UpdatePhase.checking);
    try {
      final result = await update.check();
      if (!mounted) return;
      setState(() {
        _update = result;
        _updateError = null;
        _updatePhase = result == null
            ? _UpdatePhase.latest
            : _UpdatePhase.available;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _updateError = error is AppUpdateException ? error.message : '$error';
        _updatePhase = _UpdatePhase.failed;
      });
    }
  }

  void _startAssetDownload(AppUpdateAsset asset) {
    final update = widget.update;
    if (update == null) return;
    final existing = _downloads[asset.name];
    if (existing != null && existing.active) return;
    final download = _AssetDownload();
    setState(() => _downloads[asset.name] = download);
    update
        .download(
          asset,
          onProgress: (received, total) {
            if (mounted) {
              setState(() => _recordProgress(download, received, total));
            }
          },
          onSource: (source) {
            if (mounted) {
              setState(() {
                download
                  ..sourceHost = source.host
                  ..received = 0
                  ..total = null
                  ..speedBytesPerSecond = null
                  ..speedSamples.clear();
              });
            }
          },
          isCancelled: () => download.cancelled,
        )
        .then((path) {
          if (!mounted) return;
          setState(() => download.savedPath = path);
          if (_androidInApp) {
            // 下载完成即拉起系统安装器；未授权或失败时保留手动「安装」按钮。
            update.install(path).ignore();
          }
          AkToast.show(
            context,
            _androidInApp ? '安装包已下载完成。' : '更新已保存到 $path',
            tone: AkToastTone.success,
            actionLabel: _androidInApp ? '安装' : '打开所在文件夹',
            onAction: () => _androidInApp
                ? _installUpdateFile(path)
                : _revealUpdateFile(path),
          );
        })
        .catchError((Object error) {
          if (mounted) {
            setState(() {
              download.error = error is UpdateDownloadCancelled
                  ? '已取消下载。'
                  : '$error';
            });
          }
        });
  }

  void _cancelAssetDownload(_AssetDownload download) {
    setState(() => download.cancelled = true);
  }

  /// 记录进度样本并按 3 秒滑动窗口计算实时速度。
  void _recordProgress(_AssetDownload download, int received, int? total) {
    if (received < download.received) {
      // 换源后从头下载，重置速度统计。
      download.speedSamples.clear();
      download.speedBytesPerSecond = null;
    }
    download.received = received;
    download.total = total;
    final now = DateTime.now().millisecondsSinceEpoch;
    download.speedSamples.add(MapEntry(now, received));
    while (download.speedSamples.length > 1 &&
        now - download.speedSamples.first.key >= 3000) {
      download.speedSamples.removeAt(0);
    }
    if (download.speedSamples.length > 1) {
      final first = download.speedSamples.first;
      final last = download.speedSamples.last;
      final seconds = (last.key - first.key) / 1000;
      if (seconds > 0) {
        download.speedBytesPerSecond = (last.value - first.value) / seconds;
      }
    }
  }

  Future<void> _installUpdateFile(String path) async {
    try {
      await widget.update?.install(path);
    } catch (error) {
      if (!mounted) return;
      AkToast.show(context, '无法启动安装：$error', tone: AkToastTone.danger);
    }
  }

  Future<void> _runInstaller(String path) async {
    try {
      await widget.update?.openFile(path);
    } catch (error) {
      if (!mounted) return;
      AkToast.show(context, '无法运行安装程序：$error', tone: AkToastTone.danger);
    }
  }

  Future<void> _revealUpdateFile(String path) async {
    try {
      await widget.update?.reveal(path);
    } catch (error) {
      if (mounted) {
        AkToast.show(context, '无法打开所在文件夹：$error', tone: AkToastTone.danger);
      }
    }
  }

  Widget _about() {
    final c = AkControlTheme.colorsOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AkPanel(
          child: Row(
            children: [
              Image.asset(
                'assets/images/app_icon.png',
                width: 46,
                height: 46,
                fit: BoxFit.contain,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '方舟档案室',
                      style: TextStyle(
                        fontSize: AkTypography.xl,
                        fontWeight: FontWeight.w700,
                        color: c.fg,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '明日方舟剧情离线播放器',
                      style: TextStyle(
                        fontSize: AkTypography.sm,
                        color: c.fgMuted,
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          '版本',
                          style: TextStyle(
                            fontSize: AkTypography.sm,
                            color: c.fgSubtle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          key: const ValueKey('about-version'),
                          widget.appVersion == null
                              ? '无法读取'
                              : 'v${widget.appVersion}',
                          style: AkTypography.tacticalCode.copyWith(
                            color: c.fg,
                            fontSize: AkTypography.md,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _aboutUpdate(),
        const SizedBox(height: 12),
        _aboutLinks(),
        const SizedBox(height: 12),
        _aboutNotice(),
      ],
    );
  }

  Widget _aboutUpdate() {
    final c = AkControlTheme.colorsOf(context);
    return AkPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '应用更新',
                  style: TextStyle(
                    fontSize: AkTypography.body,
                    fontWeight: FontWeight.w600,
                    color: c.fg,
                  ),
                ),
              ),
              AkButton(
                key: const ValueKey('about-check-update'),
                variant: AkButtonVariant.outline,
                size: AkControlSize.sm,
                loading: _updatePhase == _UpdatePhase.checking,
                onPressed:
                    _updatePhase == _UpdatePhase.checking ||
                        widget.update == null
                    ? null
                    : _checkUpdate,
                icon: Icons.update_outlined,
                label: _updatePhase == _UpdatePhase.checking ? '正在检查…' : '检查更新',
              ),
            ],
          ),
          const SizedBox(height: 12),
          switch (_updatePhase) {
            _UpdatePhase.idle => Text(
              widget.update == null
                  ? '此构建未接入更新检查。'
                  : '检查 GitHub 上的最新发布版本，应用内下载并显示进度、速度与剩余时间。',
              style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
            ),
            _UpdatePhase.checking => Row(
              children: [
                const AkSpinner(size: 16),
                const SizedBox(width: 10),
                Text(
                  '正在检查更新…',
                  style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
                ),
              ],
            ),
            _UpdatePhase.latest => Row(
              children: [
                Icon(Icons.check_circle_outline, size: 16, color: c.success),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '已是最新版本。',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
              ],
            ),
            _UpdatePhase.failed => Row(
              children: [
                Icon(Icons.error_outline, size: 16, color: c.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '检查更新失败：$_updateError',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.danger,
                    ),
                  ),
                ),
              ],
            ),
            _UpdatePhase.available => _updateAvailable(),
          },
        ],
      ),
    );
  }

  Widget _updateAvailable() {
    final c = AkControlTheme.colorsOf(context);
    final update = _update!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.new_releases_outlined, size: 16, color: c.warning),
            const SizedBox(width: 8),
            Text(
              '发现新版本',
              style: TextStyle(
                fontSize: AkTypography.sm,
                fontWeight: FontWeight.w700,
                color: c.warning,
              ),
            ),
            const SizedBox(width: 10),
            Text(
              update.version,
              style: AkTypography.tacticalCode.copyWith(
                color: c.fg,
                fontSize: AkTypography.md,
              ),
            ),
          ],
        ),
        if (update.notes.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          SelectableText(
            update.notes.trim(),
            style: TextStyle(
              fontSize: AkTypography.sm,
              color: c.fgSecondary,
              height: 1.7,
            ),
          ),
        ],
        const SizedBox(height: 14),
        ..._updateDownloadArea(update),
      ],
    );
  }

  /// 资产文件名中的平台标识；无匹配构建产物的平台返回 null。
  String? _assetPlatformToken() {
    return switch (defaultTargetPlatform) {
      TargetPlatform.android => '-android-',
      TargetPlatform.windows => '-windows-',
      TargetPlatform.macOS => '-macos-',
      TargetPlatform.linux => '-linux-',
      _ => null,
    };
  }

  /// 更新下载区域：Windows 同时展示安装器和便携包。
  List<Widget> _updateDownloadArea(AppUpdate update) {
    final c = AkControlTheme.colorsOf(context);
    final asset = _preferredUpdateAsset(update);
    if (asset == null) {
      return [
        Text(
          '当前平台没有可自动匹配的安装包，请在发布页面查看全部文件。',
          style: TextStyle(fontSize: AkTypography.sm, color: c.fgMuted),
        ),
        const SizedBox(height: 12),
        Align(
          alignment: Alignment.centerLeft,
          child: AkButton(
            key: const ValueKey('about-update-page'),
            variant: AkButtonVariant.outline,
            size: AkControlSize.sm,
            onPressed: widget.onOpenLink == null
                ? null
                : () => widget.onOpenLink!(update.pageUri),
            icon: Icons.open_in_new,
            label: '打开发布页面',
          ),
        ),
      ];
    }
    return [
      if (defaultTargetPlatform == TargetPlatform.android) ...[
        Text(
          '已自动匹配设备架构，直接下载安装即可。',
          style: TextStyle(fontSize: AkTypography.overline, color: c.fgSubtle),
        ),
        const SizedBox(height: 8),
      ],
      _updateAssetRow(asset),
      if (defaultTargetPlatform == TargetPlatform.windows)
        for (final portable in update.assets.where(
          (candidate) =>
              candidate.name.contains('-windows-') &&
              candidate.name.endsWith('.zip') &&
              candidate.name != asset.name,
        )) ...[const SizedBox(height: 8), _updateAssetRow(portable)],
    ];
  }

  /// 从发布资产中挑出本设备应下载的那一个安装包。
  ///
  /// Android 优先精确匹配设备 ABI，其次 universal，最后唯一候选；
  /// Windows 同时发布便携 ZIP 与安装器时优先选中安装器，界面另展示 ZIP；
  /// 其他平台只有唯一候选时给出下载入口，否则交回发布页面。
  AppUpdateAsset? _preferredUpdateAsset(AppUpdate update) {
    final token = _assetPlatformToken();
    if (token == null) return null;
    final matching = update.assets
        .where((asset) => asset.name.contains(token))
        .toList();
    if (matching.isEmpty) return null;
    if (token == '-android-') {
      final abi = widget.androidAbi ?? _androidAbi;
      if (abi != null) {
        final exact = matching
            .where((asset) => asset.name.contains('-$abi.'))
            .toList();
        if (exact.isNotEmpty) return exact.first;
      }
      final universal = matching
          .where((asset) => asset.name.contains('universal'))
          .toList();
      if (universal.isNotEmpty) return universal.first;
      if (matching.length == 1) return matching.single;
      return null;
    }
    if (token == '-windows-') {
      final installers = matching
          .where((asset) => asset.name.endsWith('-setup.exe'))
          .toList();
      if (installers.isNotEmpty) return installers.first;
    }
    return matching.length == 1 ? matching.single : null;
  }

  Future<void> _detectAndroidAbi() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    final abi = await detectAndroidAbi();
    if (mounted) setState(() => _androidAbi = abi);
  }

  Widget _updateAssetRow(AppUpdateAsset asset) {
    final c = AkControlTheme.colorsOf(context);
    final download = _downloads[asset.name];
    final active = download != null && download.active;
    final saved = download?.savedPath;
    final error = download?.error;
    // Android 与桌面端支持应用内下载，iOS 交给系统浏览器。
    final inApp = _androidInApp || widget.isDesktop;
    final total = download?.total;
    final progress = active && total != null && total > 0
        ? download.received / total
        : null;
    return Container(
      key: ValueKey('about-asset-${asset.name}'),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  asset.name,
                  style: TextStyle(fontSize: AkTypography.sm, color: c.fg),
                ),
              ),
              if (asset.bytes != null) ...[
                const SizedBox(width: 10),
                Text(
                  '${(asset.bytes! / 1048576).toStringAsFixed(1)} MB',
                  style: AkTypography.tacticalCode.copyWith(
                    fontSize: AkTypography.overline,
                    color: c.fgMuted,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          if (saved != null)
            Row(
              children: [
                Icon(Icons.check_circle_outline, size: 15, color: c.success),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _androidInApp ? '已下载安装包' : '已保存到下载目录',
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.fgSecondary,
                    ),
                  ),
                ),
                if (_androidInApp)
                  AkButton(
                    key: ValueKey('about-install-${asset.name}'),
                    variant: AkButtonVariant.primary,
                    size: AkControlSize.xs,
                    onPressed: () => _installUpdateFile(saved),
                    label: '安装',
                  )
                else if (defaultTargetPlatform == TargetPlatform.windows &&
                    asset.name.endsWith('-setup.exe'))
                  AkButton(
                    key: ValueKey('about-run-installer-${asset.name}'),
                    variant: AkButtonVariant.primary,
                    size: AkControlSize.xs,
                    onPressed: () => _runInstaller(saved),
                    label: '运行安装程序',
                  ),
                if (!_androidInApp) ...[
                  const SizedBox(width: 6),
                  AkButton(
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.xs,
                    onPressed: () => _revealUpdateFile(saved),
                    label: '打开所在文件夹',
                  ),
                ],
              ],
            )
          else if (error != null)
            Row(
              children: [
                Icon(Icons.error_outline, size: 15, color: c.danger),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    error,
                    style: TextStyle(
                      fontSize: AkTypography.sm,
                      color: c.danger,
                    ),
                  ),
                ),
                AkButton(
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.xs,
                  onPressed: inApp ? () => _startAssetDownload(asset) : null,
                  label: '重新下载',
                ),
              ],
            )
          else if (active)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AkProgress(value: progress),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _downloadProgressLabel(download),
                        style: AkTypography.tacticalCode.copyWith(
                          fontSize: AkTypography.overline,
                          color: c.fgMuted,
                        ),
                      ),
                    ),
                    AkButton(
                      variant: AkButtonVariant.ghost,
                      size: AkControlSize.xs,
                      onPressed: () => _cancelAssetDownload(download),
                      label: '取消',
                    ),
                  ],
                ),
                if (download.sourceHost != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    '下载源 ${download.sourceHost} · 失败自动换源',
                    style: TextStyle(fontSize: 10.5, color: c.fgSubtle),
                  ),
                ],
              ],
            )
          else
            Row(
              children: [
                Expanded(
                  child: Text(
                    inApp
                        ? (_androidInApp ? '下载安装包到本机' : '保存到系统下载目录')
                        : '通过系统浏览器下载',
                    style: TextStyle(
                      fontSize: AkTypography.overline,
                      color: c.fgMuted,
                    ),
                  ),
                ),
                AkButton(
                  key: ValueKey('about-download-${asset.name}'),
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: inApp
                      ? () => _startAssetDownload(asset)
                      : () => widget.onOpenLink?.call(asset.uri),
                  icon: inApp ? Icons.download_outlined : Icons.open_in_new,
                  label: '下载',
                ),
              ],
            ),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) => bytes >= 1048576
      ? '${(bytes / 1048576).toStringAsFixed(1)} MB'
      : '${(bytes / 1024).round()} KB';

  /// 进度文案：字节、百分比、实时速度与预计剩余时间。
  String _downloadProgressLabel(_AssetDownload download) {
    final total = download.total;
    final buffer = StringBuffer(
      total == null || total <= 0
          ? '${_formatBytes(download.received)} / 未知'
          : '${_formatBytes(download.received)} / ${_formatBytes(total)}'
                ' · ${(download.received * 100 / total).round()}%',
    );
    final speed = download.speedBytesPerSecond;
    if (speed != null && speed > 0) {
      buffer.write(' · ${_formatSpeed(speed)}');
      if (total != null && total > download.received) {
        buffer.write(
          ' · 剩余 ${_formatDuration((total - download.received) / speed)}',
        );
      }
    }
    return buffer.toString();
  }

  String _formatSpeed(double bytesPerSecond) => bytesPerSecond >= 1048576
      ? '${(bytesPerSecond / 1048576).toStringAsFixed(1)} MB/s'
      : '${(bytesPerSecond / 1024).toStringAsFixed(0)} KB/s';

  String _formatDuration(double seconds) {
    if (!seconds.isFinite || seconds < 0) return '—';
    final total = seconds.round();
    String two(int value) => value.toString().padLeft(2, '0');
    if (total >= 3600) {
      return '${total ~/ 3600}:${two((total % 3600) ~/ 60)}:${two(total % 60)}';
    }
    return '${two(total ~/ 60)}:${two(total % 60)}';
  }

  Widget _aboutLinks() => AkPanel(
    padding: EdgeInsets.zero,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _aboutLinkTile(
          Icons.home_work_outlined,
          '项目主页',
          'GitHub 仓库与源码',
          AppUpdateLinks.project,
        ),
        const AkDivider(),
        _aboutLinkTile(
          Icons.bug_report_outlined,
          '问题反馈',
          '在 GitHub Issues 提交问题',
          AppUpdateLinks.issues,
        ),
        const AkDivider(),
        _aboutLinkTile(
          Icons.history_outlined,
          '更新日志',
          '查看全部发布说明',
          AppUpdateLinks.releases,
        ),
      ],
    ),
  );

  Widget _aboutLinkTile(IconData icon, String title, String subtitle, Uri uri) {
    final c = AkControlTheme.colorsOf(context);
    return AkListItem(
      key: ValueKey('about-link-$title'),
      leading: Icon(icon, size: 19, color: c.fgMuted),
      title: Text(title),
      subtitle: Text(subtitle),
      trailing: Icon(Icons.open_in_new, size: 16, color: c.fgSubtle),
      onTap: widget.onOpenLink == null ? null : () => widget.onOpenLink!(uri),
    );
  }

  Widget _aboutNotice() {
    final c = AkControlTheme.colorsOf(context);
    return AkPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '数据来源与声明',
            style: TextStyle(
              fontSize: AkTypography.body,
              fontWeight: FontWeight.w600,
              color: c.fg,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '剧情脚本、目录索引与多媒体素材来自 PRTS Wiki（torappu.prts.wiki）'
            '与 Kengxxiao/ArknightsGameData 等社区解包项目，'
            '相关内容版权归鹰角网络所有。',
            style: TextStyle(
              fontSize: AkTypography.sm,
              color: c.fgSecondary,
              height: 1.7,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '本应用为社区非官方作品，与鹰角网络无关联，仅用于离线浏览剧情演出，'
            '请勿用于任何商业用途。',
            style: TextStyle(
              fontSize: AkTypography.sm,
              color: c.fgSecondary,
              height: 1.7,
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusRow(String title, String description, String status) {
    final c = AkControlTheme.colorsOf(context);
    final tone = switch (status) {
      '连接成功' => AkTagTone.successSoft,
      '连接失败' => AkTagTone.dangerSoft,
      '检测中' => AkTagTone.accentSoft,
      _ => AkTagTone.subtle,
    };
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(fontSize: AkTypography.md, color: c.fg),
              ),
              const SizedBox(height: 4),
              Text(
                description,
                style: TextStyle(
                  fontSize: AkTypography.overline,
                  color: c.fgSubtle,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        AkTag(status, tone: tone),
      ],
    );
  }

  Widget _slider(
    String title,
    double value,
    double min,
    double max,
    String label,
    ValueChanged<double>? onChanged, {
    required int divisions,
  }) {
    final c = AkControlTheme.colorsOf(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(fontSize: AkTypography.md, color: c.fg),
                ),
              ),
              Text(
                label,
                style: AkTypography.tacticalCode.copyWith(
                  color: c.fg,
                  fontSize: AkTypography.md,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Semantics(
            label: title,
            child: AkSlider(
              key: ValueKey('setting-$title'),
              value: value,
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}

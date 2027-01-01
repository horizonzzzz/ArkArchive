import 'dart:async';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show CapabilityProbeResult, DiscoveredModelInfo, sanitizeAiText;
import 'package:arknights_story_player/story_editor/agent/models_dev_catalog.dart';
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:arknights_story_player/story_editor/agent/quick_ai_setup_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 拉取对话服务 `/models` 列表时的回调；返回 null 表示请求未成功且调用方已提示原因。
typedef AiFetchChatModelsCallback =
    FutureOr<List<DiscoveredModelInfo>?> Function(
      AiSettings settings, {
      String? chatApiKey,
    });

/// 拉取生图服务 `/models` 列表时的回调；返回 null 表示请求未成功且调用方已提示原因。
typedef AiFetchImageModelsCallback =
    FutureOr<List<DiscoveredModelInfo>?> Function(
      AiSettings settings, {
      String? imageApiKey,
    });

/// 统一保存图片生成配置时的回调；返回是否保存成功。
typedef AiSaveImageConfigCallback =
    Future<bool> Function(AiImageConfig config, {String? imageApiKey});
/// 生成测试图时的回调（仅在二次确认后触发）。
typedef AiGenerateTestImageCallback =
    FutureOr<void> Function(AiSettings settings, {String? imageApiKey});


/// 控制 [AiSettingsPanel] 展示全部区块还是单一二级配置页。
enum AiSettingsSection { all, chat, image }

/// 创作设置中嵌入的 AI 设置面板。
class AiSettingsPanel extends StatefulWidget {
  const AiSettingsPanel({
    super.key,
    required this.settings,
    required this.onChanged,
    this.section = AiSettingsSection.all,
    this.chatApiKeyConfigured = false,
    this.imageApiKeyConfigured = false,
    this.chatModelCandidates = const [],
    this.chatDiscoveredModels = const [],
    this.imageModelCandidates = const [],
    this.imageDiscoveredModels = const [],
    this.onClearChatApiKey,
    this.onClearImageApiKey,
    this.onFetchChatModels,
    this.onFetchImageModels,
    this.onSaveImageConfig,
    this.generateTestImagePrompt,
    this.onGenerateTestImage,
    this.isDesktop = false,
    this.providerKeyStatuses = const <String, bool>{},
    this.onSaveChatProvider,
    this.onDeleteChatProvider,
    this.onActivateChatProvider,
    this.onFetchProviderModels,
    this.onTestChatProvider,
    this.modelsDevCatalogService,
    this.onOpenExternalLink,
  });

  final AiSettingsSection section;
  final AiSettings settings;
  final ValueChanged<AiSettings> onChanged;
  final bool chatApiKeyConfigured;
  final bool imageApiKeyConfigured;
  final List<String> chatModelCandidates;
  final List<DiscoveredModelInfo> chatDiscoveredModels;
  final List<String> imageModelCandidates;
  final List<DiscoveredModelInfo> imageDiscoveredModels;
  final VoidCallback? onClearChatApiKey;
  final VoidCallback? onClearImageApiKey;
  final AiFetchChatModelsCallback? onFetchChatModels;
  final AiFetchImageModelsCallback? onFetchImageModels;
  final AiSaveImageConfigCallback? onSaveImageConfig;
  final String? generateTestImagePrompt;
  final AiGenerateTestImageCallback? onGenerateTestImage;
  final bool isDesktop;
  final Map<String, bool> providerKeyStatuses;
  final AiSaveChatProviderCallback? onSaveChatProvider;
  final AiDeleteChatProviderCallback? onDeleteChatProvider;
  final AiActivateChatProviderCallback? onActivateChatProvider;
  final AiFetchProviderModelsCallback? onFetchProviderModels;
  final AiTestChatProviderCallback? onTestChatProvider;
  final ModelsDevCatalogService? modelsDevCatalogService;
  final FutureOr<void> Function(Uri uri)? onOpenExternalLink;

  @override
  State<AiSettingsPanel> createState() => _AiSettingsPanelState();
}

typedef AiSaveChatProviderCallback =
    Future<bool> Function(
      AiChatProviderProfile provider, {
      String? apiKey,
      bool clearApiKey,
      bool setActive,
      bool autoEnableChat,
    });

typedef AiTestChatProviderCallback =
    Future<CapabilityProbeResult?> Function(
      AiChatProviderProfile provider, {
      String? apiKey,
      bool saveOnPass,
      bool setActive,
      bool autoEnableChat,
    });

typedef AiFetchProviderModelsCallback =
    Future<List<DiscoveredModelInfo>?> Function(
      AiChatProviderProfile provider, {
      String? apiKey,
    });

typedef AiDeleteChatProviderCallback = Future<void> Function(String providerId);

typedef AiActivateChatProviderCallback =
    Future<void> Function(String providerId, {String? modelId});

class _AiSettingsPanelState extends State<AiSettingsPanel> {
  static const _defaultTestPrompt = '一张简洁的测试图片：纯色背景上放置一个几何图形，用于验证图片生成接口连通性。';

  late AiSettings _settings;
  late AiImageConfig _imageDraft;
  bool _imageDraftDirty = false;
  bool _savingImageConfig = false;
  late final TextEditingController _imageUrlCtrl;
  late final TextEditingController _imageModelCtrl;
  late final TextEditingController _imageKeyCtrl;
  bool _fetchingImageModels = false;
  bool _generatingTestImage = false;
  List<DiscoveredModelInfo> _imageDiscoveredModels =
      const <DiscoveredModelInfo>[];
  String _protocolFilter = '';
  final Set<String> _testingProviders = <String>{};
  final Map<String, String> _providerErrors = <String, String>{};
  final Map<String, bool> _localKeyStatuses = <String, bool>{};

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _imageDraft = _settings.image;
    _imageUrlCtrl = TextEditingController(text: _imageDraft.baseUrl);
    _imageModelCtrl = TextEditingController(text: _imageDraft.modelId);
    _imageKeyCtrl = TextEditingController();
    _imageDiscoveredModels = widget.imageDiscoveredModels;
  }

  @override
  void didUpdateWidget(covariant AiSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings != widget.settings) {
      final oldImage = oldWidget.settings.image;
      final newImage = widget.settings.image;
      final imageUrlChanged =
          _comparableImageBaseUrl(oldImage) != _comparableImageBaseUrl(newImage);
      _settings = widget.settings;
      // 本地有未保存草稿时不被外部刷新覆盖，避免输入中途丢失修改。
      if (!_imageDraftDirty && oldImage != newImage) {
        _imageDraft = newImage;
        _syncController(_imageUrlCtrl, _imageDraft.baseUrl);
        _syncController(_imageModelCtrl, _imageDraft.modelId);
      }
      if (imageUrlChanged) {
        _imageDiscoveredModels = widget.imageDiscoveredModels;
      }
    }
    if (oldWidget.imageDiscoveredModels != widget.imageDiscoveredModels) {
      _imageDiscoveredModels = widget.imageDiscoveredModels;
    }
    if (oldWidget.providerKeyStatuses != widget.providerKeyStatuses) {
      _localKeyStatuses.removeWhere(
        (key, value) => widget.providerKeyStatuses[key] == value,
      );
    }
  }

  void _syncController(TextEditingController ctrl, String text) {
    if (ctrl.text != text) ctrl.text = text;
  }

  @override
  void dispose() {
    _imageUrlCtrl.dispose();
    _imageModelCtrl.dispose();
    _imageKeyCtrl.dispose();
    super.dispose();
  }

  void _emit(AiSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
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

  bool get _hasUnsavedImageChanges =>
      _imageDraftDirty ||
      _imageKeyCtrl.text.trim().isNotEmpty ||
      _imageUrlCtrl.text.trim() != _imageDraft.baseUrl.trim() ||
      _imageModelCtrl.text.trim() != _imageDraft.modelId.trim();

  void _updateImage(AiImageConfig Function(AiImageConfig) update) {
    final nextImage = update(_imageDraft);
    setState(() {
      if (_comparableImageBaseUrl(_imageDraft) !=
          _comparableImageBaseUrl(nextImage)) {
        _imageDiscoveredModels = const <DiscoveredModelInfo>[];
      }
      _imageDraft = nextImage;
      _imageDraftDirty = true;
    });
  }

  Future<bool> _saveImageDraft() async {
    if (_savingImageConfig) return false;
    final rawUrl = _imageUrlCtrl.text.trim();
    final validation = AiEndpointValidator.normalizeImageBaseUrl(
      rawUrl,
      allowLanHttp: _imageDraft.allowLanHttp,
    );
    if (rawUrl.isNotEmpty && !validation.isValid) {
      return false;
    }
    final nextImage = _imageDraft.copyWith(
      baseUrl: validation.isValid ? validation.baseUrl : rawUrl,
      modelId: _imageModelCtrl.text.trim(),
    );
    final key = _imageKeyCtrl.text.trim();
    final callback = widget.onSaveImageConfig;
    setState(() => _savingImageConfig = true);
    var ok = false;
    try {
      if (callback != null) {
        ok = await callback(nextImage, imageApiKey: key.isEmpty ? null : key);
      } else {
        _settings = _settings.copyWith(image: nextImage);
        widget.onChanged(_settings);
        ok = true;
      }
    } finally {
      if (mounted) setState(() => _savingImageConfig = false);
    }
    if (!mounted) return ok;
    if (ok) {
      setState(() {
        _imageDraft = nextImage;
        _settings = _settings.copyWith(image: nextImage);
        _imageDraftDirty = false;
        _imageKeyCtrl.clear();
        _syncController(_imageUrlCtrl, nextImage.baseUrl);
        _syncController(_imageModelCtrl, nextImage.modelId);
      });
    }
    return ok;
  }


  Map<String, bool> get _keyStatuses => <String, bool>{
    ...widget.providerKeyStatuses,
    ..._localKeyStatuses,
  };

  List<DiscoveredModelInfo> get _mergedImageDiscoveredModels {
    final map = <String, DiscoveredModelInfo>{};
    final savedMatchesDraft =
        _comparableImageBaseUrl(_settings.image) ==
            _comparableImageBaseUrl(_imageDraft);
    for (final info in _imageDiscoveredModels) {
      final trimmed = info.id.trim();
      if (trimmed.isNotEmpty) map[trimmed] = info;
    }
    if (savedMatchesDraft) {
      for (final info in widget.imageDiscoveredModels) {
        final trimmed = info.id.trim();
        if (trimmed.isNotEmpty) map[trimmed] = info;
      }
      for (final id in widget.imageModelCandidates) {
        final trimmed = id.trim();
        if (trimmed.isNotEmpty) {
          map.putIfAbsent(trimmed, () => DiscoveredModelInfo(id: trimmed));
        }
      }
    }
    return map.values.toList(growable: false);
  }

  String _generateProviderId() {
    final base = 'provider_${DateTime.now().microsecondsSinceEpoch}';
    var id = base;
    var seq = 1;
    while (_settings.chat.providerById(id) != null) {
      id = '${base}_${seq++}';
    }
    return id;
  }

  String _generateCopyProviderId(String sourceId) {
    var seq = 1;
    var id = '${sourceId}_copy_$seq';
    while (_settings.chat.providerById(id) != null) {
      seq += 1;
      id = '${sourceId}_copy_$seq';
    }
    return id;
  }

  void _applyProviderLocally(
    AiChatProviderProfile provider, {
    bool setActive = false,
    bool autoEnableChat = false,
  }) {
    final existing = _settings.chat.providerById(provider.id);
    final effective =
        existing != null && existing.baseUrl.trim() != provider.baseUrl.trim()
        ? provider.copyWith(capabilityCache: null, lastLatencyMs: null)
        : provider;
    var chat = _settings.chat.withUpsertedProvider(effective);
    if (setActive) chat = chat.withActiveProvider(provider.id);
    if (autoEnableChat) chat = chat.copyWith(enabled: true);
    _settings = _settings.copyWith(chat: chat);
  }

  Future<bool> _saveProvider(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool clearApiKey = false,
    bool setActive = false,
    bool autoEnableChat = false,
  }) async {
    final callback = widget.onSaveChatProvider;
    if (callback != null) {
      try {
        final ok = await callback(
          provider,
          apiKey: apiKey,
          clearApiKey: clearApiKey,
          setActive: setActive,
          autoEnableChat: autoEnableChat,
        );
        if (!mounted) return ok;
        if (ok) {
          setState(() {
            _applyProviderLocally(
              provider,
              setActive: setActive,
              autoEnableChat: autoEnableChat,
            );
            if (apiKey != null && apiKey.trim().isNotEmpty) {
              _localKeyStatuses[provider.id] = true;
            }
            if (clearApiKey) _localKeyStatuses[provider.id] = false;
            _providerErrors.remove(provider.id);
          });
          widget.onChanged(_settings);
        }
        return ok;
      } catch (error) {
        if (mounted) {
          setState(() {
            _providerErrors[provider.id] = sanitizeAiText(
              error.toString(),
              apiKey ?? '',
              protocol: provider.protocol,
            );
          });
        }
        return false;
      }
    }
    setState(() {
      _applyProviderLocally(
        provider,
        setActive: setActive,
        autoEnableChat: autoEnableChat,
      );
      if (apiKey != null && apiKey.trim().isNotEmpty) {
        _localKeyStatuses[provider.id] = true;
      }
      if (clearApiKey) _localKeyStatuses[provider.id] = false;
      _providerErrors.remove(provider.id);
    });
    widget.onChanged(_settings);
    return true;
  }

  Future<void> _handleActivateProvider(
    AiChatProviderProfile provider, {
    String? modelId,
  }) async {
    final callback = widget.onActivateChatProvider;
    try {
      if (callback != null) {
        await callback(provider.id, modelId: modelId);
      }
      if (!mounted) return;
      final current = _settings.chat.providerById(provider.id) ?? provider;
      final updated = modelId == null
          ? current
          : current.copyWith(activeModelId: modelId);
      setState(() {
        _applyProviderLocally(updated, setActive: true);
        _providerErrors.remove(provider.id);
      });
      widget.onChanged(_settings);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _providerErrors[provider.id] = sanitizeAiText(
          error.toString(),
          '',
          protocol: provider.protocol,
        );
      });
    }
  }

  Future<void> _handleDeleteProvider(AiChatProviderProfile provider) async {
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkDialog(
        title: '删除供应商',
        size: AkDialogSize.sm,
        content: Text(
          '确定删除供应商「${provider.displayName}」吗？其独立保存的 API Key 与模型配置将一并移除。',
          style: TextStyle(
            color: AkControlTheme.colorsOf(context).fg,
            fontSize: 13,
            height: 1.5,
          ),
        ),
        actions: [
          AkButton(
            key: Key('ai-provider-delete-cancel-${provider.id}'),
            label: '取消',
            variant: AkButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          AkButton(
            key: Key('ai-provider-delete-confirm-${provider.id}'),
            label: '确认删除',
            variant: AkButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (widget.onDeleteChatProvider != null) {
        await widget.onDeleteChatProvider!(provider.id);
      }
      if (!mounted) return;
      setState(() {
        _settings = _settings.copyWith(
          chat: _settings.chat.withoutProvider(provider.id),
        );
        _localKeyStatuses.remove(provider.id);
        _providerErrors.remove(provider.id);
      });
      widget.onChanged(_settings);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _providerErrors[provider.id] = sanitizeAiText(
          error.toString(),
          '',
          protocol: provider.protocol,
        );
      });
    }
  }

  Future<void> _handleDuplicateProvider(AiChatProviderProfile provider) async {
    final clone = provider.copyWith(
      id: _generateCopyProviderId(provider.id),
      name: '${provider.displayName} 副本',
      capabilityCache: null,
      lastLatencyMs: null,
    );
    await _saveProvider(clone);
  }

  Future<void> _handleTestProvider(AiChatProviderProfile provider) async {
    if (_testingProviders.contains(provider.id)) return;
    setState(() {
      _testingProviders.add(provider.id);
      _providerErrors.remove(provider.id);
    });
    CapabilityProbeResult? probe;
    String? errorText;
    try {
      if (widget.onTestChatProvider != null) {
        probe = await widget.onTestChatProvider!(provider, saveOnPass: false);
        if (probe == null) errorText = '测试连接失败：未返回探测结果。';
      } else {
        errorText = '当前环境未提供连接测试服务。';
      }
    } catch (error) {
      errorText = sanitizeAiText(
        error.toString(),
        '',
        protocol: provider.protocol,
      );
    } finally {
      if (mounted) setState(() => _testingProviders.remove(provider.id));
    }
    if (!mounted) return;
    if (probe != null) {
      final resolvedModel = probe.resolvedModel.trim();
      final updated = provider.copyWith(
        activeModelId: provider.activeModelId.trim().isEmpty &&
                resolvedModel.isNotEmpty
            ? resolvedModel
            : provider.activeModelId,
        capabilityCache: probe.toCapabilityCache(protocol: provider.protocol),
        lastLatencyMs: probe.latencyMs,
      );
      setState(() {
        _applyProviderLocally(updated);
        _providerErrors[provider.id] = probe!.authOk
            ? ''
            : sanitizeAiText(
                probe.errorSummary ?? '连接测试未通过。',
                '',
                protocol: provider.protocol,
              );
        if (_providerErrors[provider.id]!.isEmpty) {
          _providerErrors.remove(provider.id);
        }
      });
      widget.onChanged(_settings);
    } else if (errorText != null) {
      setState(() => _providerErrors[provider.id] = errorText!);
    }
  }

  Future<List<DiscoveredModelInfo>?> _fetchModelsForProvider(
    AiChatProviderProfile provider, {
    String? apiKey,
  }) async {
    if (widget.onFetchProviderModels == null) return null;
    try {
      return await widget.onFetchProviderModels!(provider, apiKey: apiKey);
    } catch (error) {
      if (mounted) {
        setState(() {
          _providerErrors[provider.id] = sanitizeAiText(
            error.toString(),
            apiKey ?? '',
            protocol: provider.protocol,
          );
        });
      }
      return null;
    }
  }

  Future<String?> _testAndSaveProviderFromEditor(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool clearApiKey = false,
    bool setActive = false,
    bool autoEnableChat = false,
  }) async {
    final key = apiKey?.trim() ?? '';
    if (widget.onTestChatProvider != null) {
      try {
        final probe = await widget.onTestChatProvider!(
          provider,
          // 空字符串用于告知实现方本次「测试并保存」要清除独立密钥。
          apiKey: clearApiKey ? '' : (key.isEmpty ? null : key),
          saveOnPass: true,
          setActive: setActive,
          autoEnableChat: autoEnableChat,
        );
        if (probe == null) return '测试连接失败：未返回探测结果。';
        if (!probe.authOk) {
          return sanitizeAiText(
            probe.errorSummary ?? '连接测试未通过。',
            key,
            protocol: provider.protocol,
          );
        }
        if (!mounted) return null;
        final updated = provider.copyWith(
          capabilityCache: probe.toCapabilityCache(
            protocol: provider.protocol,
          ),
          lastLatencyMs: probe.latencyMs,
        );
        setState(() {
          _applyProviderLocally(
            updated,
            setActive: setActive,
            autoEnableChat: autoEnableChat,
          );
          if (key.isNotEmpty) _localKeyStatuses[provider.id] = true;
          if (clearApiKey) _localKeyStatuses[provider.id] = false;
          _providerErrors.remove(provider.id);
        });
        widget.onChanged(_settings);
        return null;
      } catch (error) {
        return sanitizeAiText(
          error.toString(),
          key,
          protocol: provider.protocol,
        );
      }
    }
    final ok = await _saveProvider(
      provider,
      apiKey: key.isEmpty ? null : key,
      clearApiKey: clearApiKey,
      setActive: setActive,
      autoEnableChat: autoEnableChat,
    );
    return ok ? null : '保存失败。';
  }

  String _quickProviderIdFor(ProviderPreset preset) {
    if (_settings.chat.providerById(preset.id) == null) return preset.id;
    return _generateProviderId();
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return;
    final custom = widget.onOpenExternalLink;
    if (custom != null) {
      await custom(uri);
      return;
    }
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // 无可用浏览器时不中断设置页操作。
    }
  }

  Future<void> _openQuickSetup() async {
    await showAkDialog<bool>(
      context: context,
      builder: (context) => QuickAiSetupSheet(
        providerIdFactory: _quickProviderIdFor,
        onTestAndSave: (draft, {required apiKey}) =>
            _testAndSaveProviderFromEditor(
              draft,
              apiKey: apiKey,
              setActive: true,
              autoEnableChat: true,
            ),
        onFetchModels: widget.onFetchProviderModels == null
            ? null
            : _fetchModelsForProvider,
        onOpenProSetup: () => unawaited(_openProviderEditor()),
        onOpenExternalLink: widget.onOpenExternalLink,
      ),
    );
  }

  Future<void> _openProviderEditor({AiChatProviderProfile? provider}) async {
    final providerId = provider?.id ?? _generateProviderId();
    await showAkDialog<bool>(
      context: context,
      builder: (context) => _ProviderEditorDialog(
        providerId: providerId,
        initial: provider,
        keyConfigured: _keyStatuses[providerId] ?? false,
        discoveredModels: widget.chatDiscoveredModels,
        modelCandidates: widget.chatModelCandidates,
        modelsDevCatalogService: widget.modelsDevCatalogService,
        onSave: (draft, {apiKey, clearApiKey = false, setActive = false}) =>
            _saveProvider(
              draft,
              apiKey: apiKey,
              clearApiKey: clearApiKey,
              setActive: setActive,
            ),
        onTestAndSave: (draft, {apiKey, clearApiKey = false}) =>
            _testAndSaveProviderFromEditor(
              draft,
              apiKey: apiKey,
              clearApiKey: clearApiKey,
            ),
        onFetchModels: _fetchModelsForProvider,
      ),
    );
  }

  Widget _labelWithHelp(
    AkSemantic c,
    String title, {
    String? help,
    Key? helpKey,
    double fontSize = 12,
    FontWeight? fontWeight,
    Color? color,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          title,
          style: TextStyle(
            color: color ?? c.fg,
            fontSize: fontSize,
            fontWeight: fontWeight,
          ),
        ),
      ),
      if (help != null && help.isNotEmpty) ...[
        const SizedBox(width: 4),
        AkHelpTip(key: helpKey, title: title, message: help),
      ],
    ],
  );

  Widget _buildChatSection(BuildContext context, AkSemantic c) {
    final chat = _settings.chat;
    final providers = chat.effectiveProviders;
    final activeId = providers.isEmpty ? '' : chat.activeProvider.id;
    final filter = _protocolFilter;
    final filtered = filter.isEmpty
        ? providers
        : providers
              .where((p) => p.protocol.name == filter)
              .toList(growable: false);
    int countFor(ChatApiProtocol protocol) =>
        providers.where((p) => p.protocol == protocol).length;

    return _sectionShell(
      title: '对话模型',
      subtitle: '用于内置 Agent 的对话、工具调用与理解参考图。',
      children: [
        Row(
          children: [
            Expanded(
              child: _labelWithHelp(
                c,
                '启用内置 Agent 对话模型',
                help: '每个供应商独立保存 API Key；测试连接会向对应服务发送一次测试请求，可能产生少量费用。',
                fontSize: 13,
              ),
            ),
            const SizedBox(width: AkSpacing.s2),
            AkSwitch(
              key: const Key('ai-settings-chat-enabled'),
              value: chat.enabled,
              semanticLabel: '启用对话模型',
              onChanged: (value) => _emit(
                _settings.copyWith(
                  chat: _settings.chat.copyWith(enabled: value),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        LayoutBuilder(
          builder: (context, constraints) {
            final protocolSelect = AkSelect<String>(
              key: const Key('ai-settings-protocol-filter'),
              value: filter,
              size: AkControlSize.sm,
              expand: true,
              mobileSheetTitle: '按协议筛选供应商',
              items: [
                AkMenuEntry(value: '', label: '全部（${providers.length}）'),
                for (final protocol in ChatApiProtocol.values)
                  AkMenuEntry(
                    value: protocol.name,
                    label: '${protocol.shortLabel}（${countFor(protocol)}）',
                  ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _protocolFilter = value);
              },
            );
            final isWide = providers.isEmpty
                ? constraints.maxWidth >= 280
                : constraints.maxWidth >= 480;
            final quickButton = providers.isEmpty
                ? null
                : AkButton(
                    key: const Key('ai-settings-quick-setup'),
                    label: '快速配置',
                    icon: Icons.bolt_outlined,
                    variant: AkButtonVariant.outline,
                    size: AkControlSize.sm,
                    expand: !isWide,
                    onPressed: () => unawaited(_openQuickSetup()),
                  );
            final addButton = AkButton(
              key: const Key('ai-settings-add-provider'),
              label: providers.isEmpty ? '专业配置' : '添加供应商',
              icon: providers.isEmpty ? Icons.tune : Icons.add,
              variant: providers.isEmpty
                  ? AkButtonVariant.outline
                  : AkButtonVariant.primary,
              size: AkControlSize.sm,
              expand: !isWide,
              onPressed: () => unawaited(_openProviderEditor()),
            );
            if (isWide) {
              return Row(
                children: [
                  Expanded(child: protocolSelect),
                  if (quickButton != null) ...[
                    const SizedBox(width: AkSpacing.s2),
                    quickButton,
                  ],
                  const SizedBox(width: AkSpacing.s2),
                  addButton,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (quickButton != null)
                  Row(
                    children: [
                      Expanded(child: quickButton),
                      const SizedBox(width: AkSpacing.s2),
                      Expanded(child: addButton),
                    ],
                  )
                else
                  addButton,
                const SizedBox(height: AkSpacing.s2),
                protocolSelect,
              ],
            );
          },
        ),
        const SizedBox(height: AkSpacing.s3),
        if (providers.isEmpty)
          Container(
            key: const Key('ai-settings-empty-guide'),
            padding: const EdgeInsets.all(AkSpacing.s3),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border(
                top: BorderSide(color: c.borderSubtle),
                right: BorderSide(color: c.borderSubtle),
                bottom: BorderSide(color: c.borderSubtle),
                left: BorderSide(color: c.accent, width: AkSpacing.barW),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '尚未添加对话供应商',
                  style: TextStyle(
                    color: c.fg,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '支持 DeepSeek、Kimi、智谱快速配置，粘贴 API Key 验证通过即自动启用；中转站或自定义协议可点右上角「专业配置」。',
                  style: TextStyle(
                    color: c.fgSecondary,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                const SizedBox(height: AkSpacing.s3),
                Wrap(
                  spacing: AkSpacing.s2,
                  runSpacing: AkSpacing.s2,
                  children: [
                    AkButton(
                      key: const Key('ai-settings-quick-setup'),
                      label: '快速配置',
                      icon: Icons.bolt_outlined,
                      variant: AkButtonVariant.primary,
                      size: AkControlSize.sm,
                      onPressed: () => unawaited(_openQuickSetup()),
                    ),
                    AkButton(
                      key: const Key('ai-settings-quick-tutorial'),
                      label: '看 DeepSeek 教程（B 站）',
                      icon: Icons.play_circle_outline,
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.sm,
                      onPressed: () =>
                          unawaited(_openExternalUrl(kDeepSeekTutorialUrl)),
                    ),
                  ],
                ),
              ],
            ),
          )
        else if (filtered.isEmpty)
          Text(
            '当前筛选条件下暂无供应商。',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          )
        else
          for (final provider in filtered)
            _buildProviderCard(
              context,
              c,
              chat,
              provider,
              isActive: provider.id == activeId,
            ),
      ],
    );
  }

  Widget _buildProviderCard(
    BuildContext context,
    AkSemantic c,
    AiChatConfig chat,
    AiChatProviderProfile provider, {
    required bool isActive,
  }) {
    final keySaved = _keyStatuses[provider.id] ?? false;
    final cache = provider.capabilityCache;
    final cacheMatches =
        cache != null &&
        cache.matchesProvider(
          provider.baseUrl,
          provider.activeModelId,
          protocol: provider.protocol,
        );
    final profile = provider.activeModelProfile;
    final errorText = _providerErrors[provider.id];
    final testing = _testingProviders.contains(provider.id);
    final subtitleUrl = provider.baseUrl.trim().isEmpty
        ? '未配置地址'
        : provider.baseUrl.trim();
    final subtitleModel = provider.activeModelId.trim().isEmpty
        ? '未选择模型'
        : provider.activeModelId.trim();

    final showVisionIcon = profile != null
        ? profile.supportsVision
        : (cacheMatches && cache.visionOk);
    final showThinkingIcon = profile != null && profile.supportsThinking;
    final showToolsIcon = cacheMatches && cache.toolsOk;
    return Container(
      key: Key('ai-provider-card-${provider.id}'),
      margin: const EdgeInsets.only(bottom: AkSpacing.s3),
      padding: const EdgeInsets.all(AkSpacing.s3),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(
          color: isActive ? c.accent : c.borderSubtle,
          width: isActive ? 1.5 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: isActive ? c.accent : c.fgMuted,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: AkSpacing.s2),
              Expanded(
                child: Text(
                  provider.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: c.fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (isActive) ...[
                const SizedBox(width: AkSpacing.s1),
                const AkTag('使用中', tone: AkTagTone.accentSoft),
              ],
              if (provider.lastLatencyMs != null) ...[
                const SizedBox(width: AkSpacing.s1),
                AkTag('${provider.lastLatencyMs}ms', tone: AkTagTone.subtle),
              ],
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          Text(
            '$subtitleModel · $subtitleUrl',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              AkTag(provider.protocol.shortLabel, tone: AkTagTone.outline),
              if (showVisionIcon)
                _ModelCapabilityBadge.vision(
                  key: Key('ai-provider-cap-vision-${provider.id}'),
                ),
              if (showThinkingIcon)
                _ModelCapabilityBadge.thinking(
                  key: Key('ai-provider-cap-thinking-${provider.id}'),
                  effort: profile.reasoningEffort.trim(),
                ),
              if (showToolsIcon)
                _ModelCapabilityBadge.tools(
                  key: Key('ai-provider-cap-tools-${provider.id}'),
                ),
              if (!keySaved && !provider.allowLanHttp)
                const AkTag('未保存密钥', tone: AkTagTone.warningSoft),
              if (cacheMatches && !cache.authOk)
                const AkTag('鉴权失败', tone: AkTagTone.dangerSoft),
              if (cacheMatches && cache.authOk && !cache.toolsOk)
                const AkTag('不支持工具调用', tone: AkTagTone.warningSoft),
              if (cacheMatches &&
                  cache.errorSummary != null &&
                  cache.errorSummary!.trim().isNotEmpty)
                AkTag(cache.errorSummary!, tone: AkTagTone.warningSoft),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          const AkDivider(),
          const SizedBox(height: AkSpacing.s1),
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            children: [
              Wrap(
                spacing: AkSpacing.s1,
                runSpacing: AkSpacing.s1,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (!isActive)
                    AkButton(
                      key: Key('ai-provider-activate-${provider.id}'),
                      label: '启用',
                      variant: AkButtonVariant.outline,
                      size: AkControlSize.sm,
                      onPressed: () =>
                          unawaited(_handleActivateProvider(provider)),
                    ),
                  AkButton(
                    key: Key('ai-provider-test-${provider.id}'),
                    label: '测试连接',
                    icon: Icons.science_outlined,
                    variant: AkButtonVariant.standard,
                    size: AkControlSize.sm,
                    loading: testing,
                    onPressed: testing
                        ? null
                        : () => unawaited(_handleTestProvider(provider)),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (provider.modelProfiles.isNotEmpty)
                    AkMenuButton<String>(
                      key: Key('ai-provider-model-menu-${provider.id}'),
                      tooltip: '快速切换模型',
                      mobileSheetTitle: '选择当前模型',
                      icon: Icons.swap_horiz,
                      size: AkControlSize.sm,
                      itemBuilder: (context) => [
                        for (final model in provider.modelProfiles.values)
                          AkMenuEntry<String>(
                            value: model.modelId,
                            label: model.modelId,
                            selected: model.modelId == provider.activeModelId,
                          ),
                      ],
                      onSelected: (modelId) => unawaited(
                        _handleActivateProvider(provider, modelId: modelId),
                      ),
                    ),
                  AkIconButton(
                    key: Key('ai-provider-edit-${provider.id}'),
                    tooltip: '编辑',
                    icon: Icons.edit_outlined,
                    size: AkControlSize.sm,
                    onPressed: () =>
                        unawaited(_openProviderEditor(provider: provider)),
                  ),
                  AkIconButton(
                    key: Key('ai-provider-duplicate-${provider.id}'),
                    tooltip: '复制',
                    icon: Icons.copy_outlined,
                    size: AkControlSize.sm,
                    onPressed: () =>
                        unawaited(_handleDuplicateProvider(provider)),
                  ),
                  AkIconButton(
                    key: Key('ai-provider-delete-${provider.id}'),
                    tooltip: '删除',
                    icon: Icons.delete_outline,
                    size: AkControlSize.sm,
                    onPressed: () =>
                        unawaited(_handleDeleteProvider(provider)),
                  ),
                ],
              ),
            ],
          ),
          if (errorText != null && errorText.isNotEmpty) ...[
            const SizedBox(height: AkSpacing.s2),
            AkNotice(
              text: errorText,
              tone: AkNoticeTone.danger,
              icon: Icons.error_outline,
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _handleFetchImageModels() async {
    if (_fetchingImageModels || widget.onFetchImageModels == null) return;
    final imageKey = _imageKeyCtrl.text.trim();
    if (_hasUnsavedImageChanges) {
      final saved = await _saveImageDraft();
      if (!saved || !mounted) return;
    }
    setState(() => _fetchingImageModels = true);
    List<DiscoveredModelInfo>? result;
    try {
      result = await widget.onFetchImageModels!(
        _settings,
        imageApiKey: imageKey.isEmpty ? null : imageKey,
      );
    } finally {
      if (mounted) setState(() => _fetchingImageModels = false);
    }
    if (!mounted || result == null) return;
    setState(() => _imageDiscoveredModels = result!);
    if (result.isNotEmpty) {
      await _openImageModelPicker(result);
    }
  }

  Future<void> _openImageModelPicker(List<DiscoveredModelInfo> models) async {
    if (models.isEmpty || !mounted) return;
    final selectedId = await showAkDialog<String>(
      context: context,
      builder: (context) => _ImageModelPickerDialog(
        models: models,
        activeModelId: _imageDraft.modelId.trim(),
      ),
    );
    if (selectedId == null || selectedId.trim().isEmpty || !mounted) return;
    final nextId = selectedId.trim();
    _imageModelCtrl.text = nextId;
    _updateImage((s) => s.copyWith(modelId: nextId));
  }

  Future<void> _handleGenerateTestImage() async {
    if (_generatingTestImage || widget.onGenerateTestImage == null) return;
    // 测试前先保存未落盘草稿，避免测试旧配置或 URL 变更后仍用旧密钥。
    if (_hasUnsavedImageChanges) {
      final saved = await _saveImageDraft();
      if (!saved || !mounted) return;
    }
    final prompt = (widget.generateTestImagePrompt ?? _defaultTestPrompt).trim();
    final host = _serviceHost(
      AiEndpointValidator.normalizeImageBaseUrl(
        _imageUrlCtrl.text.trim(),
        allowLanHttp: _imageDraft.allowLanHttp,
      ),
    );
    final confirmed = await showAkDialog<bool>(
      context: context,
      builder: (context) => AkDialog(
        title: '生成测试图',
        size: AkDialogSize.sm,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '将使用当前图片服务（${host ?? '未配置'}）生成一张测试图：\n\n$prompt',
              style: TextStyle(
                color: AkControlTheme.colorsOf(context).fg,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: AkSpacing.s2),
            const AkNotice(
              text: '该请求会调用生图服务并可能产生费用，请确认后再继续。',
              tone: AkNoticeTone.warning,
              icon: Icons.payments_outlined,
            ),
          ],
        ),
        actions: [
          AkButton(
            key: const Key('ai-settings-generate-test-cancel'),
            label: '取消',
            variant: AkButtonVariant.ghost,
            onPressed: () => Navigator.of(context).pop(false),
          ),
          AkButton(
            key: const Key('ai-settings-generate-test-confirm'),
            label: '确认生成测试图',
            variant: AkButtonVariant.primary,
            onPressed: () => Navigator.of(context).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _generatingTestImage = true);
    try {
      await widget.onGenerateTestImage!(
        _settings,
        imageApiKey: _imageKeyCtrl.text.trim().isEmpty
            ? null
            : _imageKeyCtrl.text.trim(),
      );
    } finally {
      if (mounted) setState(() => _generatingTestImage = false);
    }
  }

  String? _serviceHost(EndpointValidationResult validation) {
    final raw = validation.baseUrl;
    if (raw.isEmpty) return null;
    return Uri.tryParse(raw)?.host;
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return switch (widget.section) {
      AiSettingsSection.chat => _buildChatSection(context, c),
      AiSettingsSection.image => _buildImageSection(context, c),
      AiSettingsSection.all => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildChatSection(context, c),
          const SizedBox(height: AkSpacing.s4),
          _buildImageSection(context, c),
        ],
      ),
    };
  }

  Widget _sectionShell({
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    final showHeader = widget.section == AiSettingsSection.all;
    return AkPanel(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showHeader) ...[
            Text(
              title,
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 2),
            Text(
              subtitle,
              style: TextStyle(
                color: AkControlTheme.colorsOf(context).fgSecondary,
                fontSize: 12,
              ),
            ),
            const SizedBox(height: AkSpacing.s3),
          ],
          ...children,
        ],
      ),
    );
  }

  Widget _buildImageSection(BuildContext context, AkSemantic c) {
    final image = _imageDraft;
    final validation = AiEndpointValidator.normalizeImageBaseUrl(
      _imageUrlCtrl.text.trim(),
      allowLanHttp: image.allowLanHttp,
    );
    final statusLabel = switch (image.status) {
      ImageServiceStatus.unconfigured => '未配置',
      ImageServiceStatus.configured => '已配置',
      ImageServiceStatus.verified => '已验证生成',
      ImageServiceStatus.unavailable => '不可用',
    };
    final statusTone = switch (image.status) {
      ImageServiceStatus.unconfigured => AkTagTone.subtle,
      ImageServiceStatus.configured => AkTagTone.accentSoft,
      ImageServiceStatus.verified => AkTagTone.successSoft,
      ImageServiceStatus.unavailable => AkTagTone.dangerSoft,
    };
    final hasResolvedEndpoints =
        validation.isValid &&
        validation.generationsUrl != null &&
        validation.editsUrl != null;
    return _sectionShell(
      title: '图片生成（可选）',
      subtitle: '独立于对话服务，仅在确认提议卡后才会调用并可能产生费用。',
      children: [
        Row(
          children: [
            Expanded(
              child: _labelWithHelp(
                c,
                '启用图片生成',
                help: '独立于对话服务，仅在确认提议卡后才会调用并可能产生费用。',
                fontSize: 13,
              ),
            ),
            AkTag(
              statusLabel,
              key: const Key('ai-settings-image-status'),
              tone: statusTone,
            ),
            const SizedBox(width: AkSpacing.s2),
            AkSwitch(
              key: const Key('ai-settings-image-enabled'),
              value: image.enabled,
              semanticLabel: '启用图片生成',
              onChanged: (value) =>
                  _updateImage((s) => s.copyWith(enabled: value)),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        _labelWithHelp(
          c,
          '图片服务 URL（独立）',
          helpKey: const Key('ai-settings-image-url-help'),
          help: hasResolvedEndpoints
              ? '文生图：${validation.generationsUrl}\n参考图编辑：${validation.editsUrl}'
              : '填写图片生成服务的基础地址（如 https://api.openai.com/v1）。',
          fontSize: 11,
          color: c.fgSecondary,
        ),
        const SizedBox(height: 4),
        AkInput(
          key: const Key('ai-settings-image-url'),
          controller: _imageUrlCtrl,
          hintText: 'https://api.openai.com/v1',
          errorText: _imageUrlCtrl.text.trim().isNotEmpty && !validation.isValid
              ? '地址无效：${validation.error}'
              : null,
          onChanged: (value) =>
              _updateImage((s) => s.copyWith(baseUrl: value.trim())),
        ),
        if (image.allowLanHttp || validation.hasPlaintextWarning) ...[
          const SizedBox(height: AkSpacing.s2),
          AkNotice(
            key: const Key('ai-settings-image-plaintext-warning'),
            text:
                '已允许图片服务使用本地/局域网 http:// 明文连接：参考图与密钥将以明文传输。'
                '${validation.plaintextWarning != null ? '\n${validation.plaintextWarning}' : ''}',
            tone: AkNoticeTone.warning,
            icon: Icons.lock_open_outlined,
          ),
        ],
        const SizedBox(height: AkSpacing.s2),
        Row(
          children: [
            Expanded(
              child: Text(
                '允许本地/局域网 http:// 地址',
                style: TextStyle(color: c.fg, fontSize: 13),
              ),
            ),
            AkSwitch(
              key: const Key('ai-settings-image-allow-lan'),
              value: image.allowLanHttp,
              semanticLabel: '允许图片服务使用局域网 HTTP',
              onChanged: (value) =>
                  _updateImage((s) => s.copyWith(allowLanHttp: value)),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: AkInput(
                key: const Key('ai-settings-image-api-key'),
                controller: _imageKeyCtrl,
                labelText: '图片服务 API Key（独立）',
                hintText: widget.imageApiKeyConfigured
                    ? '已保存密钥，输入新密钥可替换'
                    : '输入图片服务 API Key（独立于对话密钥，需单独填写）',
                obscureText: true,
                onChanged: (_) => setState(() {}),
              ),
            ),
            const SizedBox(width: AkSpacing.s2),
            AkButton(
              key: const Key('ai-settings-clear-image-key'),
              label: '清除密钥',
              icon: Icons.key_off_outlined,
              variant: AkButtonVariant.outline,
              size: AkControlSize.sm,
              onPressed: widget.onClearImageApiKey,
            ),
          ],
        ),
        if (widget.imageApiKeyConfigured) ...[
          const SizedBox(height: AkSpacing.s1),
          const Align(
            alignment: Alignment.centerLeft,
            child: AkTag('图片密钥已保存', tone: AkTagTone.successSoft),
          ),
        ],
        const SizedBox(height: AkSpacing.s3),
        _buildImageModelInputBlock(context),
        const SizedBox(height: AkSpacing.s3),
        AkAccordion(
          key: const Key('ai-settings-image-advanced'),
          title: '高级参数',
          trailing: AkTag(
            image.supportsEdits ? '支持编辑' : '仅文生图',
            tone: image.supportsEdits
                ? AkTagTone.successSoft
                : AkTagTone.warningSoft,
          ),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '支持参考图编辑（/images/edits）',
                    style: TextStyle(color: c.fg, fontSize: 12),
                  ),
                ),
                AkSwitch(
                  key: const Key('ai-settings-image-supports-edits'),
                  value: image.supportsEdits,
                  compact: true,
                  semanticLabel: '支持参考图编辑',
                  onChanged: (value) => _updateImage(
                    (s) => s.copyWith(supportsEdits: value),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AkSpacing.s2),
            Text(
              '返回格式',
              style: TextStyle(color: c.fgSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            AkSelect<String>(
              key: const Key('ai-settings-image-response-format'),
              value: image.sendResponseFormat == null
                  ? ''
                  : (image.sendResponseFormat! ? 'true' : 'false'),
              size: AkControlSize.sm,
              expand: true,
              items: const [
                AkMenuEntry(value: '', label: '自动（gpt-image-* 默认不发送）'),
                AkMenuEntry(
                  value: 'true',
                  label: '发送 response_format: b64_json',
                ),
                AkMenuEntry(value: 'false', label: '不发送'),
              ],
              onChanged: (value) {
                if (value == null) return;
                _updateImage(
                  (s) => s.copyWith(
                    sendResponseFormat: value.isEmpty ? null : value == 'true',
                  ),
                );
              },
            ),
            const SizedBox(height: AkSpacing.s2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '请求透明背景',
                    style: TextStyle(color: c.fg, fontSize: 12),
                  ),
                ),
                AkSwitch(
                  key: const Key('ai-settings-image-transparent-background'),
                  value: image.supportsTransparentBackground,
                  compact: true,
                  semanticLabel: '请求透明背景',
                  onChanged: (value) => _updateImage(
                    (s) => s.copyWith(supportsTransparentBackground: value),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        Wrap(
          spacing: AkSpacing.s2,
          runSpacing: AkSpacing.s1,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AkButton(
              key: const Key('ai-settings-save-image-config'),
              label: '保存配置',
              icon: Icons.save_outlined,
              variant: AkButtonVariant.primary,
              loading: _savingImageConfig,
              onPressed: _savingImageConfig
                  ? null
                  : () => unawaited(_saveImageDraft()),
            ),
            AkButton(
              key: const Key('ai-settings-generate-test-image'),
              label: '生成测试图',
              icon: Icons.image_outlined,
              variant: AkButtonVariant.outline,
              loading: _generatingTestImage,
              onPressed: (!image.enabled || widget.onGenerateTestImage == null)
                  ? null
                  : _handleGenerateTestImage,
            ),
            if (_hasUnsavedImageChanges)
              const AkTag(
                '有未保存修改',
                key: Key('ai-settings-image-dirty'),
                tone: AkTagTone.warningSoft,
              ),
            if (!image.enabled) ...[
              const AkHelpTip(
                title: '生成测试图',
                message: '请先启用图片生成后再生成测试图。',
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildImageModelInputBlock(BuildContext context) {
    final discovered = _mergedImageDiscoveredModels;
    return LayoutBuilder(
      builder: (context, constraints) {
        final input = AkInput(
          key: const Key('ai-settings-image-model'),
          controller: _imageModelCtrl,
          labelText: '图片模型 ID（可手填）',
          hintText: '例如 gpt-image-1',
          onChanged: (value) =>
              _updateImage((s) => s.copyWith(modelId: value.trim())),
        );
        final actionButtons = Wrap(
          spacing: AkSpacing.s2,
          runSpacing: AkSpacing.s1,
          children: [
            AkButton(
              key: const Key('ai-settings-fetch-image-models'),
              label: '获取模型',
              icon: Icons.cloud_download_outlined,
              variant: AkButtonVariant.outline,
              size: AkControlSize.sm,
              loading: _fetchingImageModels,
              onPressed: widget.onFetchImageModels == null
                  ? null
                  : _handleFetchImageModels,
            ),
            if (discovered.isNotEmpty)
              AkButton(
                key: const Key('ai-settings-open-image-model-picker'),
                label: '从列表选择（${discovered.length}）',
                icon: Icons.view_list_outlined,
                variant: AkButtonVariant.ghost,
                size: AkControlSize.sm,
                onPressed: () => unawaited(_openImageModelPicker(discovered)),
              ),
          ],
        );
        if (constraints.maxWidth >= 560) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(child: input),
              const SizedBox(width: AkSpacing.s2),
              actionButtons,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            input,
            const SizedBox(height: AkSpacing.s2),
            actionButtons,
          ],
        );
      },
    );
  }

}

class _ImageModelPickerDialog extends StatefulWidget {
  const _ImageModelPickerDialog({
    required this.models,
    required this.activeModelId,
  });

  final List<DiscoveredModelInfo> models;
  final String activeModelId;

  @override
  State<_ImageModelPickerDialog> createState() =>
      _ImageModelPickerDialogState();
}

class _ImageModelPickerDialogState extends State<_ImageModelPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  String? _selectedId;

  @override
  void initState() {
    super.initState();
    if (widget.activeModelId.isNotEmpty &&
        widget.models.any((m) => m.id == widget.activeModelId)) {
      _selectedId = widget.activeModelId;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<DiscoveredModelInfo> get _filteredModels {
    final needle = _query.trim().toLowerCase();
    if (needle.isEmpty) return widget.models;
    return widget.models
        .where(
          (info) =>
              info.id.toLowerCase().contains(needle) ||
              (info.displayName?.toLowerCase().contains(needle) ?? false),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final filtered = _filteredModels;
    return AkDialog(
      title: '选择图片模型',
      subtitle: '展示服务返回的全部模型，可输入关键词搜索后单选填入。',
      size: AkDialogSize.md,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          AkInput(
            key: const Key('ai-image-model-picker-search'),
            controller: _searchCtrl,
            hintText: '搜索模型 ID 或名称',
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: AkSpacing.s2),
          Text(
            '共 ${filtered.length} 个候选',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s2),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: filtered.isEmpty
                ? Container(
                    padding: const EdgeInsets.all(AkSpacing.s4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: Text(
                      '没有匹配的模型。',
                      style: TextStyle(color: c.fgSecondary, fontSize: 12),
                    ),
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const AkDivider(),
                      itemBuilder: (context, index) {
                        final info = filtered[index];
                        final isCurrent = info.id == widget.activeModelId;
                        return InkWell(
                          key: Key('ai-image-model-picker-item-${info.id}'),
                          onTap: () => setState(() => _selectedId = info.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AkSpacing.s2,
                              vertical: AkSpacing.s2,
                            ),
                            child: Row(
                              children: [
                                AkRadio<String>(
                                  value: info.id,
                                  groupValue: _selectedId ?? '',
                                  onChanged: (value) =>
                                      setState(() => _selectedId = value),
                                ),
                                const SizedBox(width: AkSpacing.s2),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        info.id,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: c.fg,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (info.displayName != null)
                                        Text(
                                          info.displayName!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: c.fgSecondary,
                                            fontSize: 11,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                if (isCurrent) ...[
                                  const SizedBox(width: AkSpacing.s1),
                                  const AkTag(
                                    '当前',
                                    tone: AkTagTone.accentSoft,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      actions: [
        AkButton(
          label: '取消',
          variant: AkButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('ai-image-model-picker-confirm'),
          label: '使用所选模型',
          variant: AkButtonVariant.primary,
          onPressed: _selectedId == null
              ? null
              : () => Navigator.of(context).pop(_selectedId),
        ),
      ],
    );
  }
}

class _ModelPickerResult {
  const _ModelPickerResult({
    required this.selected,
    required this.setFirstActive,
  });

  final List<DiscoveredModelInfo> selected;
  final bool setFirstActive;
}

class _ModelPickerDialog extends StatefulWidget {
  const _ModelPickerDialog({
    required this.models,
    required this.existingIds,
    required this.activeModelId,
  });

  final List<DiscoveredModelInfo> models;
  final Set<String> existingIds;
  final String activeModelId;

  @override
  State<_ModelPickerDialog> createState() => _ModelPickerDialogState();
}

class _ModelPickerDialogState extends State<_ModelPickerDialog> {
  final TextEditingController _searchCtrl = TextEditingController();
  final Set<String> _selectedIds = <String>{};
  String _query = '';

  @override
  void initState() {
    super.initState();
    // 仅在当前模型尚未加入配置列表时预选它，避免“导入并设为当前”误选已添加的旧模型。
    if (widget.activeModelId.isNotEmpty &&
        !widget.existingIds.contains(widget.activeModelId) &&
        widget.models.any((m) => m.id == widget.activeModelId)) {
      _selectedIds.add(widget.activeModelId);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  List<DiscoveredModelInfo> get _filteredModels {
    final needle = _query.trim().toLowerCase();
    if (needle.isEmpty) return widget.models;
    return widget.models
        .where(
          (info) =>
              info.id.toLowerCase().contains(needle) ||
              (info.displayName?.toLowerCase().contains(needle) ?? false),
        )
        .toList(growable: false);
  }

  void _submit({required bool setFirstActive}) {
    final byId = {for (final info in widget.models) info.id: info};
    final selected = <DiscoveredModelInfo>[
      for (final id in _selectedIds)
        if (byId[id] != null) byId[id]!,
    ];
    Navigator.of(context).pop(
      _ModelPickerResult(selected: selected, setFirstActive: setFirstActive),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final filtered = _filteredModels;
    return AkDialog(
      title: '选择模型',
      subtitle: '勾选需要加入配置的模型；重新导入会保留已有模型的手动配置。',
      size: AkDialogSize.md,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          AkInput(
            key: const Key('ai-model-picker-search'),
            controller: _searchCtrl,
            hintText: '搜索模型 ID 或名称',
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: AkSpacing.s2),
          Row(
            children: [
              Expanded(
                child: Text(
                  '共 ${filtered.length} 个候选，已勾选 ${_selectedIds.length} 个',
                  style: TextStyle(color: c.fgSecondary, fontSize: 12),
                ),
              ),
              AkButton(
                label: '全选当前',
                variant: AkButtonVariant.link,
                size: AkControlSize.xs,
                onPressed: filtered.isEmpty
                    ? null
                    : () => setState(() {
                        for (final info in filtered) {
                          _selectedIds.add(info.id);
                        }
                      }),
              ),
              const SizedBox(width: AkSpacing.s2),
              AkButton(
                label: '清空',
                variant: AkButtonVariant.link,
                size: AkControlSize.xs,
                onPressed: _selectedIds.isEmpty
                    ? null
                    : () => setState(_selectedIds.clear),
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 320),
            child: filtered.isEmpty
                ? Container(
                    padding: const EdgeInsets.all(AkSpacing.s4),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: Text(
                      '没有匹配的模型。',
                      style: TextStyle(color: c.fgSecondary, fontSize: 12),
                    ),
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: c.bgSurface2,
                      border: Border.all(color: c.borderSubtle),
                    ),
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: filtered.length,
                      separatorBuilder: (_, _) => const AkDivider(),
                      itemBuilder: (context, index) {
                        final info = filtered[index];
                        final checked = _selectedIds.contains(info.id);
                        final exists = widget.existingIds.contains(info.id);
                        return InkWell(
                          onTap: () => setState(() {
                            if (checked) {
                              _selectedIds.remove(info.id);
                            } else {
                              _selectedIds.add(info.id);
                            }
                          }),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: AkSpacing.s2,
                              vertical: AkSpacing.s2,
                            ),
                            child: Row(
                              children: [
                                AkCheckbox(
                                  key: Key('ai-model-picker-item-${info.id}'),
                                  value: checked,
                                  semanticLabel: '选择模型 ${info.id}',
                                  onChanged: (value) => setState(() {
                                    if (value == true) {
                                      _selectedIds.add(info.id);
                                    } else {
                                      _selectedIds.remove(info.id);
                                    }
                                  }),
                                ),
                                const SizedBox(width: AkSpacing.s2),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        info.id,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: c.fg,
                                          fontSize: 13,
                                        ),
                                      ),
                                      if (info.displayName != null)
                                        Text(
                                          info.displayName!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            color: c.fgSecondary,
                                            fontSize: 11,
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: AkSpacing.s1),
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (exists) ...[
                                      const AkTag(
                                        '已添加',
                                        tone: AkTagTone.outline,
                                      ),
                                      if (info.supportsVision == true ||
                                          info.supportsThinking == true)
                                        const SizedBox(width: 4),
                                    ],
                                    if (info.supportsVision == true)
                                      _ModelCapabilityBadge.vision(
                                        key: Key(
                                          'ai-model-picker-cap-vision-${info.id}',
                                        ),
                                      ),
                                    if (info.supportsVision == true &&
                                        info.supportsThinking == true)
                                      const SizedBox(width: 4),
                                    if (info.supportsThinking == true)
                                      _ModelCapabilityBadge.thinking(
                                        key: Key(
                                          'ai-model-picker-cap-thinking-${info.id}',
                                        ),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
      actions: [
        AkButton(
          label: '取消',
          variant: AkButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
        AkButton(
          key: const Key('ai-model-picker-import'),
          label: '导入所选（${_selectedIds.length}）',
          variant: AkButtonVariant.outline,
          onPressed: _selectedIds.isEmpty
              ? null
              : () => _submit(setFirstActive: false),
        ),
        AkButton(
          key: const Key('ai-model-picker-import-and-use'),
          label: '导入并设为当前',
          variant: AkButtonVariant.primary,
          onPressed: _selectedIds.isEmpty
              ? null
              : () => _submit(setFirstActive: true),
        ),
      ],
    );
  }
}

class _ProviderEditorDialog extends StatefulWidget {
  const _ProviderEditorDialog({
    required this.providerId,
    required this.initial,
    required this.keyConfigured,
    required this.discoveredModels,
    required this.modelCandidates,
    required this.onSave,
    required this.onTestAndSave,
    this.onFetchModels,
    this.modelsDevCatalogService,
  });

  final String providerId;
  final AiChatProviderProfile? initial;
  final bool keyConfigured;
  final List<DiscoveredModelInfo> discoveredModels;
  final List<String> modelCandidates;
  final Future<bool> Function(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool clearApiKey,
    bool setActive,
  })
  onSave;
  final Future<String?> Function(
    AiChatProviderProfile provider, {
    String? apiKey,
    bool clearApiKey,
  })
  onTestAndSave;
  final Future<List<DiscoveredModelInfo>?> Function(
    AiChatProviderProfile provider, {
    String? apiKey,
  })?
  onFetchModels;
  final ModelsDevCatalogService? modelsDevCatalogService;

  @override
  State<_ProviderEditorDialog> createState() => _ProviderEditorDialogState();
}

class _ProviderEditorDialogState extends State<_ProviderEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _apiKeyCtrl;
  late final TextEditingController _modelInputCtrl;
  late final TextEditingController _customHeadersCtrl;
  late final TextEditingController _anthropicVersionCtrl;
  late final TextEditingController _maxOutputFieldCtrl;
  late ChatApiProtocol _protocol;
  late bool _allowLanHttp;
  late ChatApiCompat _compat;
  late Map<String, AiModelProfile> _profiles;
  late String _activeModelId;
  late String _presetId;
  late String _selectedPresetId = '';
  late String _googleApiVersion;
  late bool _keyConfigured;
  bool _clearApiKey = false;
  bool _saving = false;
  bool _testing = false;
  bool _fetching = false;
  String? _error;
  final Set<String> _expandedModelIds = <String>{};
  final Map<String, TextEditingController> _effortControllers =
      <String, TextEditingController>{};
  final Map<String, TextEditingController> _contextWindowControllers =
      <String, TextEditingController>{};
  final Map<String, TextEditingController> _thinkingBudgetControllers =
      <String, TextEditingController>{};
  final Map<String, TextEditingController> _maxOutputControllers =
      <String, TextEditingController>{};
  final Map<String, String?> _contextWindowErrors = <String, String?>{};
  final Map<String, String?> _thinkingBudgetErrors = <String, String?>{};
  final Map<String, String?> _maxOutputErrors = <String, String?>{};
  final Map<String, Set<ModelProfileField>> _userModifiedModelFields =
      <String, Set<ModelProfileField>>{};
  final Set<String> _fetchingMetaModels = <String>{};
  final Map<String, ({String text, bool isError})> _modelMetaNotices =
      <String, ({String text, bool isError})>{};
  List<DiscoveredModelInfo> _discoveredModels = const <DiscoveredModelInfo>[];

  static const List<String> _quickEffortPresets = <String>[
    'low',
    'medium',
    'high',
    'xhigh',
    'max',
  ];

  bool get _isNew => widget.initial == null;

  ModelsDevCatalogService get _catalogService =>
      widget.modelsDevCatalogService ?? ModelsDevCatalogService.shared;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameCtrl = TextEditingController(text: initial?.name ?? '');
    _urlCtrl = TextEditingController(text: initial?.baseUrl ?? '');
    _apiKeyCtrl = TextEditingController();
    _modelInputCtrl = TextEditingController();
    _customHeadersCtrl = TextEditingController(
      text: _formatHeaders(initial?.compat.customHeaders ?? const {}),
    );
    _compat = initial?.compat ?? const ChatApiCompat();
    _anthropicVersionCtrl = TextEditingController(
      text: _compat.anthropicVersion,
    );
    _maxOutputFieldCtrl = TextEditingController(
      text: _compat.maxOutputTokensField,
    );
    _googleApiVersion = _compat.googleApiVersion ?? '';
    _protocol = initial?.protocol ?? ChatApiProtocol.openaiCompletions;
    _allowLanHttp = initial?.allowLanHttp ?? false;
    _profiles = Map<String, AiModelProfile>.from(
      initial?.modelProfiles ?? const <String, AiModelProfile>{},
    );
    _activeModelId = initial?.activeModelId ?? '';
    _presetId = initial?.presetId ?? '';
    _keyConfigured = widget.keyConfigured;
    for (final entry in _profiles.entries) {
      final initialFields = <ModelProfileField>{};
      final p = entry.value;
      if (p.reasoningEfforts.isNotEmpty) {
        initialFields.add(ModelProfileField.reasoningEfforts);
      }
      if (p.reasoningEffort.trim().isNotEmpty) {
        initialFields.add(ModelProfileField.reasoningEffort);
      }
      if (p.contextWindowTokens != null) {
        initialFields.add(ModelProfileField.contextWindowTokens);
      }
      if (p.maxOutputTokens != null) {
        initialFields.add(ModelProfileField.maxOutputTokens);
      }
      if (initialFields.isNotEmpty) {
        _userModifiedModelFields[entry.key] = initialFields;
      }
    }
    if (_activeModelId.isNotEmpty) _expandedModelIds.add(_activeModelId);
    _discoveredModels = widget.discoveredModels;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _apiKeyCtrl.dispose();
    _modelInputCtrl.dispose();
    _customHeadersCtrl.dispose();
    _anthropicVersionCtrl.dispose();
    _maxOutputFieldCtrl.dispose();
    for (final controller in _effortControllers.values) {
      controller.dispose();
    }
    for (final controller in _contextWindowControllers.values) {
      controller.dispose();
    }
    for (final controller in _thinkingBudgetControllers.values) {
      controller.dispose();
    }
    for (final controller in _maxOutputControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  static String _formatHeaders(Map<String, String> headers) => headers.entries
      .map((entry) => '${entry.key}: ${entry.value}')
      .join('\n');

  Map<String, String> _parseCustomHeaders() {
    final raw = <String, String>{};
    for (final line in _customHeadersCtrl.text.split('\n')) {
      final trimmed = line.trim();
      if (trimmed.isEmpty) continue;
      final index = trimmed.indexOf(':');
      if (index <= 0) continue;
      final key = trimmed.substring(0, index).trim();
      final value = trimmed.substring(index + 1).trim();
      if (key.isEmpty) continue;
      raw[key] = value;
    }
    return ChatApiCompat.sanitizeHeaders(raw);
  }

  bool get _hasSensitiveCustomHeader {
    for (final key in _parseCustomHeaders().keys) {
      final lower = key.toLowerCase();
      if (lower.contains('authorization') ||
          lower.contains('key') ||
          lower.contains('token')) {
        return true;
      }
    }
    return false;
  }

  ChatApiCompat _buildCompat() => _compat.copyWith(
    maxOutputTokensField: _maxOutputFieldCtrl.text.trim(),
    anthropicVersion: _anthropicVersionCtrl.text.trim().isEmpty
        ? '2023-06-01'
        : _anthropicVersionCtrl.text.trim(),
    googleApiVersion: _googleApiVersion.isEmpty ? null : _googleApiVersion,
    customHeaders: _parseCustomHeaders(),
  );

  AiChatProviderProfile _buildProvider() {
    final compat = _buildCompat();
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      _urlCtrl.text.trim(),
      protocol: _protocol,
      allowLanHttp: _allowLanHttp,
      compat: compat,
    );
    final normalizedUrl = validation.isValid
        ? validation.baseUrl
        : _urlCtrl.text.trim();
    final initial = widget.initial;
    final urlChanged =
        initial != null && initial.baseUrl.trim() != normalizedUrl.trim();
    return AiChatProviderProfile(
      id: widget.providerId,
      name: _nameCtrl.text.trim(),
      protocol: _protocol,
      presetId: _presetId,
      baseUrl: normalizedUrl,
      allowLanHttp: _allowLanHttp,
      activeModelId: _activeModelId.trim(),
      modelProfiles: Map<String, AiModelProfile>.unmodifiable(_profiles),
      compat: compat,
      capabilityCache: urlChanged ? null : initial?.capabilityCache,
      lastLatencyMs: urlChanged ? null : initial?.lastLatencyMs,
    );
  }

  DiscoveredModelInfo? _discoveredInfoFor(String modelId) {
    final trimmed = modelId.trim();
    for (final info in _discoveredModels) {
      if (info.id == trimmed) return info;
    }
    for (final info in widget.discoveredModels) {
      if (info.id == trimmed) return info;
    }
    return null;
  }

  AiModelProfile _newProfile(String modelId) {
    final trimmed = modelId.trim();
    final discovered = _discoveredInfoFor(trimmed);
    final preset = chatProviderPresetById(_presetId);
    if (preset != null) {
      return preset.buildModelProfile(trimmed, discovered: discovered);
    }
    return AiModelProfile(
      modelId: trimmed,
      displayName: discovered?.displayName ?? '',
      supportsVision: discovered?.supportsVision ?? true,
      supportsThinking: discovered?.supportsThinking ?? false,
      contextWindowTokens: discovered?.contextWindowTokens,
    );
  }

  void _markFieldModified(String modelId, ModelProfileField field) {
    _userModifiedModelFields
        .putIfAbsent(modelId, () => <ModelProfileField>{})
        .add(field);
  }

  Future<void> _fetchModelMetadata(AiModelProfile profile) async {
    final modelId = profile.modelId;
    if (_fetchingMetaModels.contains(modelId)) return;
    setState(() {
      _fetchingMetaModels.add(modelId);
      _modelMetaNotices.remove(modelId);
    });
    ModelsDevLookupResult result;
    try {
      result = await _catalogService.lookupModel(
        modelId,
        providerPresetId: _presetId.isEmpty ? null : _presetId,
        baseUrl: _urlCtrl.text.trim(),
      );
    } finally {
      if (mounted) setState(() => _fetchingMetaModels.remove(modelId));
    }
    if (!mounted) return;
    if (!result.found) {
      setState(() {
        _modelMetaNotices[modelId] = (
          text: result.error ?? '未能匹配到模型参数，请手动填写。',
          isError: true,
        );
      });
      return;
    }
    final latest = _profiles[modelId] ?? profile;
    final modified =
        _userModifiedModelFields[modelId] ?? const <ModelProfileField>{};
    final merged = ModelsDevCatalogService.mergeProfile(
      current: latest,
      fetched: result.profile!,
      userModifiedFields: modified,
    );
    setState(() {
      _profiles[modelId] = merged.profile;
      _expandedModelIds.add(modelId);
      if (merged.appliedFields.contains(ModelProfileField.contextWindowTokens)) {
        final tokens = merged.profile.contextWindowTokens;
        final ctrl = _contextWindowControllers[modelId];
        if (ctrl != null && tokens != null) {
          ctrl.text = AiModelProfile.formatContextWindowTokens(tokens);
        }
        _contextWindowErrors.remove(modelId);
      }
      if (merged.appliedFields.contains(ModelProfileField.maxOutputTokens)) {
        final maxOut = merged.profile.maxOutputTokens;
        final ctrl = _maxOutputControllers[modelId];
        if (ctrl != null && maxOut != null) {
          ctrl.text = '$maxOut';
        }
        _maxOutputErrors.remove(modelId);
      }
      final source = result.matchedProviderId == null
          ? 'models.dev'
          : 'models.dev (${result.matchedProviderId})';
      final suffix = merged.skippedCustomFields.isEmpty
          ? ''
          : '，已保留手动修改项';
      _modelMetaNotices[modelId] = (
        text: '已从 $source 回填参数$suffix。',
        isError: false,
      );
    });
  }

  void _upsertProfile(AiModelProfile profile, {bool expand = false}) {
    setState(() {
      _profiles[profile.modelId] = profile;
      if (expand) _expandedModelIds.add(profile.modelId);
    });
  }

  void _removeProfile(String modelId) {
    setState(() {
      _profiles.remove(modelId);
      _expandedModelIds.remove(modelId);
      _userModifiedModelFields.remove(modelId);
      _modelMetaNotices.remove(modelId);
      if (_activeModelId.trim() == modelId) _activeModelId = '';
    });
  }

  void _addTypedModel() {
    final id = _modelInputCtrl.text.trim();
    if (id.isEmpty) return;
    if (_profiles.containsKey(id)) {
      setState(() {
        _expandedModelIds.add(id);
        _activeModelId = id;
      });
      _modelInputCtrl.clear();
      return;
    }
    setState(() {
      _profiles[id] = _newProfile(id);
      _expandedModelIds.add(id);
      if (_activeModelId.trim().isEmpty) _activeModelId = id;
      _modelInputCtrl.clear();
    });
  }

  void _applyPreset(ProviderPreset preset) {
    final profile = preset.toProviderProfile(profileId: widget.providerId);
    setState(() {
      _selectedPresetId = preset.id;
      _presetId = preset.id;
      _nameCtrl.text = profile.name;
      _protocol = profile.protocol;
      _urlCtrl.text = profile.baseUrl;
      _allowLanHttp = profile.allowLanHttp;
      _compat = profile.compat;
      _anthropicVersionCtrl.text = _compat.anthropicVersion;
      _maxOutputFieldCtrl.text = _compat.maxOutputTokensField;
      _googleApiVersion = _compat.googleApiVersion ?? '';
      _customHeadersCtrl.text = _formatHeaders(_compat.customHeaders);
      _activeModelId = profile.activeModelId;
      _error = null;
    });
  }

  void _addSampleModel(String modelId) {
    setState(() {
      if (!_profiles.containsKey(modelId)) {
        _profiles[modelId] = _newProfile(modelId);
      }
      if (_activeModelId.trim().isEmpty) _activeModelId = modelId;
      _expandedModelIds.add(modelId);
    });
  }

  TextEditingController _effortController(String modelId) =>
      _effortControllers.putIfAbsent(modelId, TextEditingController.new);

  void _addReasoningEfforts(AiModelProfile profile, String raw) {
    final parts = raw.split(RegExp(r'[,，\s]+'));
    final merged = AiModelProfile.normalizeReasoningEfforts([
      ...profile.reasoningEfforts,
      ...parts,
    ]);
    _effortController(profile.modelId).clear();
    if (merged.length == profile.reasoningEfforts.length) return;
    _markFieldModified(profile.modelId, ModelProfileField.reasoningEfforts);
    _upsertProfile(
      profile.copyWith(reasoningEfforts: List<String>.unmodifiable(merged)),
      expand: true,
    );
  }

  void _removeReasoningEffort(AiModelProfile profile, String effort) {
    final next = profile.reasoningEfforts
        .where((value) => value != effort)
        .toList(growable: false);
    final nextEffort = profile.reasoningEffort.trim() == effort
        ? ''
        : profile.reasoningEffort;
    _markFieldModified(profile.modelId, ModelProfileField.reasoningEfforts);
    if (nextEffort != profile.reasoningEffort) {
      _markFieldModified(profile.modelId, ModelProfileField.reasoningEffort);
    }
    _upsertProfile(
      profile.copyWith(
        reasoningEfforts: List<String>.unmodifiable(next),
        reasoningEffort: nextEffort,
      ),
      expand: true,
    );
  }

  TextEditingController _contextWindowController(AiModelProfile profile) {
    return _contextWindowControllers.putIfAbsent(profile.modelId, () {
      final tokens = profile.contextWindowTokens;
      return TextEditingController(
        text: tokens == null
            ? ''
            : AiModelProfile.formatContextWindowTokens(tokens),
      );
    });
  }

  TextEditingController _thinkingBudgetController(AiModelProfile profile) =>
      _thinkingBudgetControllers.putIfAbsent(
        profile.modelId,
        () => TextEditingController(
          text: profile.thinkingBudgetTokens == null
              ? ''
              : '${profile.thinkingBudgetTokens}',
        ),
      );

  TextEditingController _maxOutputController(AiModelProfile profile) =>
      _maxOutputControllers.putIfAbsent(
        profile.modelId,
        () => TextEditingController(
          text: profile.maxOutputTokens == null
              ? ''
              : '${profile.maxOutputTokens}',
        ),
      );

  void _clearModelFieldError(Map<String, String?> errors, String modelId) {
    if (errors.remove(modelId) != null) setState(() {});
  }

  /// 统一解析各模型的数值输入框；任一非法时只在对应输入框报错并展开该模型行。
  bool _commitModelNumericInputs() {
    final thinkingErrors = <String, String?>{};
    final maxOutputErrors = <String, String?>{};
    final contextErrors = <String, String?>{};
    final updates = <String, AiModelProfile>{};
    for (final profile in _profiles.values) {
      final modelId = profile.modelId;
      final thinkingRaw =
          _thinkingBudgetControllers[modelId]?.text.trim() ??
              (profile.thinkingBudgetTokens == null
                  ? ''
                  : '${profile.thinkingBudgetTokens}');
      int? thinking;
      if (thinkingRaw.isNotEmpty) {
        final parsed = int.tryParse(thinkingRaw);
        if (parsed == null || parsed == 0 || parsed < -1) {
          thinkingErrors[modelId] = '思考预算请输入 -1 或正整数';
        } else {
          thinking = parsed;
        }
      }
      final maxOutputRaw =
          _maxOutputControllers[modelId]?.text.trim() ??
              (profile.maxOutputTokens == null ? '' : '${profile.maxOutputTokens}');
      int? maxOutput;
      if (maxOutputRaw.isNotEmpty) {
        final parsed = int.tryParse(maxOutputRaw);
        if (parsed == null || parsed <= 0) {
          maxOutputErrors[modelId] = '最大输出 Token 请输入正整数';
        } else {
          maxOutput = parsed;
        }
      }
      final contextRaw =
          _contextWindowControllers[modelId]?.text.trim() ??
              (profile.contextWindowTokens == null
                  ? ''
                  : AiModelProfile.formatContextWindowTokens(
                      profile.contextWindowTokens!,
                    ));
      int? contextTokens;
      if (contextRaw.isNotEmpty) {
        final parsed = AiModelProfile.parseContextWindowTokens(contextRaw);
        if (parsed == null) {
          contextErrors[modelId] = '无效的上下文上限，请输入正整数或带 k/m 后缀的数值';
        } else {
          contextTokens = parsed;
        }
      }
      if (thinkingErrors.containsKey(modelId) ||
          maxOutputErrors.containsKey(modelId) ||
          contextErrors.containsKey(modelId)) {
        _expandedModelIds.add(modelId);
        continue;
      }
      updates[modelId] = profile.copyWith(
        thinkingBudgetTokens: thinking,
        clearThinkingBudgetTokens: thinking == null,
        maxOutputTokens: maxOutput,
        clearMaxOutputTokens: maxOutput == null,
        contextWindowTokens: contextTokens,
        clearContextWindowTokens: contextTokens == null,
      );
    }
    setState(() {
      _profiles.addAll(updates);
      _thinkingBudgetErrors
        ..clear()
        ..addAll(thinkingErrors);
      _maxOutputErrors
        ..clear()
        ..addAll(maxOutputErrors);
      _contextWindowErrors
        ..clear()
        ..addAll(contextErrors);
    });
    return thinkingErrors.isEmpty &&
        maxOutputErrors.isEmpty &&
        contextErrors.isEmpty;
  }

  Future<void> _fetchModels() async {
    if (_fetching || widget.onFetchModels == null) return;
    setState(() {
      _fetching = true;
      _error = null;
    });
    List<DiscoveredModelInfo>? result;
    try {
      result = await widget.onFetchModels!(
        _buildProvider(),
        apiKey: _apiKeyCtrl.text.trim().isEmpty
            ? null
            : _apiKeyCtrl.text.trim(),
      );
    } finally {
      if (mounted) setState(() => _fetching = false);
    }
    if (!mounted || result == null) return;
    setState(() => _discoveredModels = result!);
    if (result.isNotEmpty) await _openModelPicker(result);
  }

  Future<void> _openModelPicker(List<DiscoveredModelInfo> models) async {
    if (models.isEmpty || !mounted) return;
    final selection = await showAkDialog<_ModelPickerResult>(
      context: context,
      builder: (context) => _ModelPickerDialog(
        models: models,
        existingIds: _profiles.keys.toSet(),
        activeModelId: _activeModelId.trim(),
      ),
    );
    if (selection == null || selection.selected.isEmpty || !mounted) return;
    setState(() {
      for (final info in selection.selected) {
        // 保留用户已手动调整过的模型配置，不因重新导入被覆盖。
        _profiles.putIfAbsent(info.id, () => _newProfile(info.id));
      }
      final firstId = selection.selected.first.id;
      if (selection.setFirstActive ||
          _activeModelId.trim().isEmpty ||
          selection.selected.length == 1) {
        _activeModelId = firstId;
        _expandedModelIds.add(firstId);
      }
    });
  }

  Future<void> _submitSave() async {
    if (_saving || _testing) return;
    if (!_commitModelNumericInputs()) return;
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      _urlCtrl.text.trim(),
      protocol: _protocol,
      allowLanHttp: _allowLanHttp,
      compat: _buildCompat(),
    );
    if (_urlCtrl.text.trim().isNotEmpty && !validation.isValid) {
      setState(() => _error = '服务地址无效：${validation.error ?? '请检查地址格式'}');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final key = _apiKeyCtrl.text.trim();
    try {
      final ok = await widget.onSave(
        _buildProvider(),
        apiKey: key.isEmpty ? null : key,
        clearApiKey: _clearApiKey,
        setActive: false,
      );
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = '保存供应商失败，请检查配置后重试。');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _submitTestAndSave() async {
    if (_saving || _testing) return;
    if (!_commitModelNumericInputs()) return;
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      _urlCtrl.text.trim(),
      protocol: _protocol,
      allowLanHttp: _allowLanHttp,
      compat: _buildCompat(),
    );
    if (_urlCtrl.text.trim().isNotEmpty && !validation.isValid) {
      setState(() => _error = '服务地址无效：${validation.error ?? '请检查地址格式'}');
      return;
    }
    setState(() {
      _testing = true;
      _error = null;
    });
    final key = _apiKeyCtrl.text.trim();
    try {
      final error = await widget.onTestAndSave(
        _buildProvider(),
        apiKey: key.isEmpty ? null : key,
        clearApiKey: _clearApiKey,
      );
      if (!mounted) return;
      if (error == null) {
        Navigator.of(context).pop(true);
      } else {
        setState(() => _error = error);
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  String _thinkingHint() {
    return switch (_protocol) {
      ChatApiProtocol.anthropicMessages =>
        'Anthropic 可设置 thinking 预算，或使用高级兼容中的 adaptive effort。',
      ChatApiProtocol.googleGenerativeAi =>
        'Gemini 3 建议使用思考档位，Gemini 2.5 建议使用思考预算。',
      _ => '部分兼容服务支持 thinking budget，不填则使用服务端默认。',
    };
  }

  Widget _dialogLabel(
    AkSemantic c,
    String title, {
    String? help,
    Key? helpKey,
    double fontSize = 11,
    FontWeight? fontWeight,
    Color? color,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: Text(
          title,
          style: TextStyle(
            color: color ?? c.fgSecondary,
            fontSize: fontSize,
            fontWeight: fontWeight,
          ),
        ),
      ),
      if (help != null && help.isNotEmpty) ...[
        const SizedBox(width: 4),
        AkHelpTip(key: helpKey, title: title, message: help),
      ],
    ],
  );

  Widget _modelRow(BuildContext context, AkSemantic c, AiModelProfile profile) {
    final modelId = profile.modelId;
    final expanded = _expandedModelIds.contains(modelId);
    final isActive = modelId == _activeModelId.trim();
    final header = InkWell(
      onTap: () {
        setState(() {
          if (!_expandedModelIds.add(modelId)) {
            _expandedModelIds.remove(modelId);
          }
        });
      },
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AkSpacing.s2,
          vertical: AkSpacing.s2,
        ),
        child: Row(
          children: [
            AkRadio<String>(
              value: modelId,
              groupValue: _activeModelId.trim(),
              onChanged: (value) {
                setState(() {
                  _activeModelId = value;
                  _expandedModelIds.add(value);
                });
              },
            ),
            const SizedBox(width: AkSpacing.s1),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    modelId,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: c.fg,
                      fontSize: 13,
                      fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                  if (profile.displayName.isNotEmpty &&
                      profile.displayName != modelId)
                    Text(
                      profile.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.fgSecondary, fontSize: 11),
                    ),
                ],
              ),
            ),
            if (profile.supportsVision || profile.supportsThinking) ...[
              const SizedBox(width: AkSpacing.s2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (profile.supportsVision)
                    _ModelCapabilityBadge.vision(
                      key: Key('ai-model-profile-cap-vision-$modelId'),
                    ),
                  if (profile.supportsVision && profile.supportsThinking)
                    const SizedBox(width: 4),
                  if (profile.supportsThinking)
                    _ModelCapabilityBadge.thinking(
                      key: Key('ai-model-profile-cap-thinking-$modelId'),
                      effort: profile.reasoningEffort.trim(),
                    ),
                ],
              ),
            ],
            const SizedBox(width: 4),
            AkIconButton(
              key: Key('ai-model-profile-expand-$modelId'),
              tooltip: expanded ? '收起模型配置' : '展开模型配置',
              size: AkControlSize.xs,
              icon: expanded ? Icons.expand_less : Icons.expand_more,
              onPressed: () {
                setState(() {
                  if (!_expandedModelIds.add(modelId)) {
                    _expandedModelIds.remove(modelId);
                  }
                });
              },
            ),
            AkIconButton(
              key: Key('ai-model-profile-remove-$modelId'),
              tooltip: '移除模型配置',
              size: AkControlSize.xs,
              icon: Icons.delete_outline,
              onPressed: () => _removeProfile(modelId),
            ),
          ],
        ),
      ),
    );

    return Container(
      key: Key('ai-model-profile-$modelId'),
      margin: const EdgeInsets.only(bottom: AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: isActive ? c.accent : c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          if (expanded) ...[
            const AkDivider(),
            Padding(
              padding: const EdgeInsets.all(AkSpacing.s3),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '模型参数',
                          style: TextStyle(
                            color: c.fgSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      AkButton(
                        key: Key('ai-model-profile-fetch-meta-$modelId'),
                        label: '拉取参数',
                        icon: Icons.cloud_sync_outlined,
                        size: AkControlSize.xs,
                        variant: AkButtonVariant.outline,
                        loading: _fetchingMetaModels.contains(modelId),
                        onPressed: _fetchingMetaModels.contains(modelId)
                            ? null
                            : () => unawaited(_fetchModelMetadata(profile)),
                      ),
                    ],
                  ),
                  if (_modelMetaNotices[modelId] != null) ...[
                    const SizedBox(height: AkSpacing.s2),
                    AkNotice(
                      key: Key('ai-model-profile-meta-notice-$modelId'),
                      tone: _modelMetaNotices[modelId]!.isError
                          ? AkNoticeTone.warning
                          : AkNoticeTone.success,
                      text: _modelMetaNotices[modelId]!.text,
                    ),
                  ],
                  const SizedBox(height: AkSpacing.s2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '支持图片输入',
                          style: TextStyle(color: c.fg, fontSize: 12),
                        ),
                      ),
                      AkSwitch(
                        key: Key('ai-model-profile-vision-$modelId'),
                        value: profile.supportsVision,
                        compact: true,
                        semanticLabel: '$modelId 支持图片输入',
                        onChanged: (value) {
                          _markFieldModified(
                            modelId,
                            ModelProfileField.supportsVision,
                          );
                          _upsertProfile(
                            profile.copyWith(supportsVision: value),
                            expand: true,
                          );
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: AkSpacing.s2),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          '支持思考',
                          style: TextStyle(color: c.fg, fontSize: 12),
                        ),
                      ),
                      AkSwitch(
                        key: Key('ai-model-profile-thinking-$modelId'),
                        value: profile.supportsThinking,
                        compact: true,
                        semanticLabel: '$modelId 支持思考',
                        onChanged: (value) {
                          _markFieldModified(
                            modelId,
                            ModelProfileField.supportsThinking,
                          );
                          _upsertProfile(
                            profile.copyWith(supportsThinking: value),
                            expand: true,
                          );
                        },
                      ),
                    ],
                  ),
                  if (profile.supportsThinking) ...[
                    const SizedBox(height: AkSpacing.s2),
                    _dialogLabel(
                      c,
                      '可用思考强度',
                      help: '填写服务商支持的思考强度取值（如 low、medium、high），可点选快捷档位或用逗号批量录入；不选则使用服务端默认。',
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: AkSpacing.s1,
                      runSpacing: AkSpacing.s1,
                      children: [
                        for (final presetEffort in _quickEffortPresets)
                          if (!profile.reasoningEfforts.contains(presetEffort))
                            AkChip(
                              key: Key(
                                'ai-model-profile-effort-quick-$modelId-$presetEffort',
                              ),
                              label: '+ $presetEffort',
                              onTap: () =>
                                  _addReasoningEfforts(profile, presetEffort),
                            ),
                      ],
                    ),
                    const SizedBox(height: AkSpacing.s1),
                    Row(
                      children: [
                        Expanded(
                          child: AkInput(
                            key: Key('ai-model-profile-efforts-input-$modelId'),
                            controller: _effortController(modelId),
                            hintText: '例如 low, medium, high',
                            compact: true,
                            onSubmitted: (value) =>
                                _addReasoningEfforts(profile, value),
                          ),
                        ),
                        const SizedBox(width: AkSpacing.s2),
                        AkButton(
                          key: Key('ai-model-profile-efforts-add-$modelId'),
                          label: '添加',
                          size: AkControlSize.sm,
                          variant: AkButtonVariant.standard,
                          onPressed: () => _addReasoningEfforts(
                            profile,
                            _effortController(modelId).text,
                          ),
                        ),
                      ],
                    ),
                    if (profile.reasoningEfforts.isNotEmpty) ...[
                      const SizedBox(height: AkSpacing.s1),
                      Wrap(
                        spacing: AkSpacing.s1,
                        runSpacing: AkSpacing.s1,
                        children: [
                          for (final effort in profile.reasoningEfforts)
                            AkChip(
                              key: Key(
                                'ai-model-profile-effort-chip-$modelId-$effort',
                              ),
                              label: effort,
                              selected: profile.reasoningEffort == effort,
                              onDeleted: () =>
                                  _removeReasoningEffort(profile, effort),
                            ),
                        ],
                      ),
                    ],
                    const SizedBox(height: AkSpacing.s2),
                    Text(
                      '默认思考强度',
                      style: TextStyle(color: c.fgSecondary, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
                    AkSelect<String>(
                      key: Key('ai-model-profile-effort-$modelId'),
                      value: profile.reasoningEffort,
                      size: AkControlSize.sm,
                      expand: true,
                      items: [
                        const AkMenuEntry(value: '', label: '自动（不传）'),
                        for (final effort in profile.reasoningEfforts)
                          AkMenuEntry(value: effort, label: effort),
                      ],
                      onChanged: (value) {
                        if (value == null) return;
                        _markFieldModified(
                          modelId,
                          ModelProfileField.reasoningEffort,
                        );
                        _upsertProfile(
                          profile.copyWith(reasoningEffort: value),
                          expand: true,
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: AkSpacing.s3),
                  AkAccordion(
                    key: Key('ai-model-profile-tokens-section-$modelId'),
                    title: 'Token 与上下文',
                    initiallyExpanded: true,
                    children: [
                      if (profile.supportsThinking) ...[
                        _dialogLabel(
                          c,
                          '思考预算 Token（可选）',
                          help: _thinkingHint(),
                        ),
                        const SizedBox(height: 4),
                        AkInput(
                          key: Key(
                            'ai-model-profile-thinking-budget-input-$modelId',
                          ),
                          controller: _thinkingBudgetController(profile),
                          hintText: '留空默认，如 -1（动态）或 8192',
                          errorText: _thinkingBudgetErrors[modelId],
                          compact: true,
                          onChanged: (_) => _clearModelFieldError(
                            _thinkingBudgetErrors,
                            modelId,
                          ),
                          onSubmitted: (_) => _commitModelNumericInputs(),
                        ),
                        const SizedBox(height: AkSpacing.s2),
                      ],
                      Text(
                        '最大输出 Token（可选）',
                        style: TextStyle(color: c.fgSecondary, fontSize: 11),
                      ),
                      const SizedBox(height: 4),
                      AkInput(
                        key: Key(
                          'ai-model-profile-max-output-input-$modelId',
                        ),
                        controller: _maxOutputController(profile),
                        hintText: '留空使用协议默认',
                        errorText: _maxOutputErrors[modelId],
                        compact: true,
                        onChanged: (_) {
                          _markFieldModified(
                            modelId,
                            ModelProfileField.maxOutputTokens,
                          );
                          _clearModelFieldError(_maxOutputErrors, modelId);
                        },
                        onSubmitted: (_) => _commitModelNumericInputs(),
                      ),
                      const SizedBox(height: AkSpacing.s2),
                      _dialogLabel(
                        c,
                        '上下文上限',
                        help:
                            '留空默认 ${AiModelProfile.formatContextWindowTokens(AiModelProfile.defaultContextWindowTokens)}，达到上限 85% 时为模型折叠早期历史（完整对话日志仍保留）。',
                      ),
                      const SizedBox(height: 4),
                      AkInput(
                        key: Key('ai-model-profile-context-input-$modelId'),
                        controller: _contextWindowController(profile),
                        hintText:
                            '留空默认 ${AiModelProfile.formatContextWindowTokens(AiModelProfile.defaultContextWindowTokens)}，如 128K 或 150000',
                        errorText: _contextWindowErrors[modelId],
                        compact: true,
                        onChanged: (_) {
                          _markFieldModified(
                            modelId,
                            ModelProfileField.contextWindowTokens,
                          );
                          _clearModelFieldError(_contextWindowErrors, modelId);
                        },
                        onSubmitted: (_) => _commitModelNumericInputs(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetBar(AkSemantic c) {
    final entries = <AkMenuEntry<String>>[];
    void addGroup(String title, ProviderPresetGroup group) {
      final list = kChatProviderPresets
          .where((p) => p.group == group)
          .toList(growable: false);
      if (list.isEmpty) return;
      if (entries.isNotEmpty) entries.add(const AkMenuEntry.divider());
      entries.add(AkMenuEntry.header(title));
      for (final preset in list) {
        entries.add(AkMenuEntry(value: preset.id, label: preset.name));
      }
    }

    addGroup('官方供应商', ProviderPresetGroup.official);
    addGroup('聚合与兼容服务', ProviderPresetGroup.aggregator);
    addGroup('本地与自定义', ProviderPresetGroup.localCustom);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dialogLabel(
          c,
          '预设模板（可选）',
          help: '选择预设可自动填入推荐协议、服务地址与兼容参数，填入后仍可自由修改。',
        ),
        const SizedBox(height: 4),
        AkSelect<String>(
          key: const Key('ai-provider-preset-select'),
          value: _selectedPresetId.isEmpty ? null : _selectedPresetId,
          placeholder: '选择供应商预设模板',
          mobileSheetTitle: '选择预设模板',
          size: AkControlSize.sm,
          expand: true,
          items: entries,
          onChanged: (presetId) {
            if (presetId == null) return;
            for (final preset in kChatProviderPresets) {
              if (preset.id == presetId) {
                _applyPreset(preset);
                break;
              }
            }
          },
        ),
        const SizedBox(height: AkSpacing.s3),
      ],
    );
  }

  Widget _buildModelSection(BuildContext context, AkSemantic c) {
    final samples = <String>{};
    if (_selectedPresetId.isNotEmpty) {
      for (final preset in kChatProviderPresets) {
        if (preset.id == _selectedPresetId) samples.addAll(preset.sampleModels);
      }
    }
    final profiles = _profiles.values.toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _dialogLabel(
          c,
          '模型列表与能力配置',
          help: '可为每个模型单独配置是否支持图片输入、是否支持思考、思考预算与上下文上限。默认允许发送图片。',
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: c.fg,
        ),
        const SizedBox(height: AkSpacing.s2),
        LayoutBuilder(
          builder: (context, constraints) {
            final input = AkInput(
              key: const Key('ai-settings-chat-model'),
              controller: _modelInputCtrl,
              hintText: _activeModelId.trim().isEmpty
                  ? '当前模型 ID（可手填，如 gpt-4o-mini）'
                  : '添加其他模型 ID',
              onChanged: (value) {
                if (_activeModelId.trim().isEmpty) {
                  setState(() => _activeModelId = value.trim());
                } else {
                  setState(() {});
                }
              },
            );
            final actions = Wrap(
              spacing: AkSpacing.s2,
              runSpacing: AkSpacing.s1,
              children: [
                AkButton(
                  key: const Key('ai-settings-fetch-models'),
                  label: '获取模型',
                  icon: Icons.cloud_download_outlined,
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  loading: _fetching,
                  onPressed: widget.onFetchModels == null
                      ? null
                      : () => unawaited(_fetchModels()),
                ),
                AkButton(
                  key: const Key('ai-settings-add-model'),
                  label: '添加模型',
                  icon: Icons.add,
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.sm,
                  onPressed: _addTypedModel,
                ),
              ],
            );
            if (constraints.maxWidth >= 520) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: input),
                  const SizedBox(width: AkSpacing.s2),
                  actions,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                input,
                const SizedBox(height: AkSpacing.s2),
                actions,
              ],
            );
          },
        ),
        if (samples.isNotEmpty) ...[
          const SizedBox(height: AkSpacing.s2),
          Text(
            '预设示例模型（点击快速添加）',
            style: TextStyle(color: c.fgSecondary, fontSize: 11),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            children: [
              for (final sample in samples)
                AkChip(
                  key: Key('ai-provider-editor-sample-$sample'),
                  label: sample,
                  selected: _profiles.containsKey(sample),
                  onTap: () => _addSampleModel(sample),
                ),
            ],
          ),
        ],
        const SizedBox(height: AkSpacing.s3),
        if (profiles.isEmpty)
          Container(
            padding: const EdgeInsets.all(AkSpacing.s3),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border.all(color: c.borderSubtle),
            ),
            child: Text(
              '尚未添加模型。点击「获取模型」拉取可用列表，或填写模型 ID 后点击「添加模型」。',
              style: TextStyle(color: c.fgSecondary, fontSize: 12),
            ),
          )
        else
          for (final profile in profiles)
            _modelRow(context, c, profile),
      ],
    );
  }

  Widget _buildCompatSection(AkSemantic c) {
    return AkAccordion(
      key: const Key('ai-provider-editor-compat'),
      title: '高级兼容参数',
      subtitle: '仅在网关兼容、鉴权头或思考参数有特殊要求时调整。',
      children: [
          Text(
            '鉴权头写入方式',
            style: TextStyle(color: c.fgSecondary, fontSize: 11),
          ),
          const SizedBox(height: 4),
          AkSelect<ChatAuthHeaderMode>(
            key: const Key('ai-provider-editor-auth-header'),
            value: _compat.authHeaderMode,
            size: AkControlSize.sm,
            expand: true,
            items: [
              for (final mode in ChatAuthHeaderMode.values)
                AkMenuEntry(value: mode, label: mode.label),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _compat = _compat.copyWith(authHeaderMode: value);
              });
            },
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            '思考参数传输方式',
            style: TextStyle(color: c.fgSecondary, fontSize: 11),
          ),
          const SizedBox(height: 4),
          AkSelect<ThinkingWireMode>(
            key: const Key('ai-provider-editor-thinking-wire'),
            value: _compat.thinkingWireMode,
            size: AkControlSize.sm,
            expand: true,
            items: [
              for (final mode in ThinkingWireMode.values)
                AkMenuEntry(value: mode, label: mode.label),
            ],
            onChanged: (value) {
              if (value == null) return;
              setState(() {
                _compat = _compat.copyWith(thinkingWireMode: value);
              });
            },
          ),
          const SizedBox(height: AkSpacing.s3),
          Text(
            '最大输出 Token 字段名（留空按协议默认）',
            style: TextStyle(color: c.fgSecondary, fontSize: 11),
          ),
          const SizedBox(height: 4),
          AkInput(
            key: const Key('ai-provider-editor-max-output-field'),
            controller: _maxOutputFieldCtrl,
            hintText: '例如 max_completion_tokens',
            compact: true,
          ),
          if (_protocol == ChatApiProtocol.anthropicMessages) ...[
            const SizedBox(height: AkSpacing.s3),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '移除 Anthropic 默认 beta 头',
                    style: TextStyle(color: c.fg, fontSize: 12),
                  ),
                ),
                AkSwitch(
                  key: const Key('ai-provider-editor-strip-beta'),
                  value: _compat.stripAnthropicDefaultBeta,
                  compact: true,
                  semanticLabel: '移除 Anthropic 默认 beta 头',
                  onChanged: (value) => setState(() {
                    _compat = _compat.copyWith(
                      stripAnthropicDefaultBeta: value,
                    );
                  }),
                ),
              ],
            ),
            const SizedBox(height: AkSpacing.s2),
            Text(
              'Anthropic-Version',
              style: TextStyle(color: c.fgSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            AkInput(
              key: const Key('ai-provider-editor-anthropic-version'),
              controller: _anthropicVersionCtrl,
              hintText: '2023-06-01',
              compact: true,
            ),
          ],
          if (_protocol == ChatApiProtocol.googleGenerativeAi) ...[
            const SizedBox(height: AkSpacing.s3),
            Text(
              'Gemini API 版本',
              style: TextStyle(color: c.fgSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            AkSelect<String>(
              key: const Key('ai-provider-editor-google-version'),
              value: _googleApiVersion,
              size: AkControlSize.sm,
              expand: true,
              items: const [
                AkMenuEntry(value: '', label: '自动（协议默认）'),
                AkMenuEntry(value: 'v1beta', label: 'v1beta'),
                AkMenuEntry(value: 'v1', label: 'v1'),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() => _googleApiVersion = value);
              },
            ),
          ],
          const SizedBox(height: AkSpacing.s3),
          _dialogLabel(
            c,
            '自定义请求头（每行 Header: Value）',
            help: '危险头（Host、Content-Length、Transfer-Encoding、Connection）会被自动过滤。',
          ),
          const SizedBox(height: 4),
          AkInput(
            key: const Key('ai-provider-editor-custom-headers'),
            controller: _customHeadersCtrl,
            hintText: 'X-Custom-Header: value',
            maxLines: 3,
            minLines: 2,
            onChanged: (_) => setState(() {}),
          ),
          if (_hasSensitiveCustomHeader) ...[
            const SizedBox(height: AkSpacing.s2),
            const AkNotice(
              key: Key('ai-provider-editor-header-risk-warning'),
              text: '自定义请求头中包含 authorization / key / token 字段，请确认不会泄漏密钥。',
              tone: AkNoticeTone.warning,
              icon: Icons.warning_amber_outlined,
            ),
          ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final validation = AiEndpointValidator.normalizeChatBaseUrlForProtocol(
      _urlCtrl.text.trim(),
      protocol: _protocol,
      allowLanHttp: _allowLanHttp,
      compat: _buildCompat(),
    );
    final actualUrl = validation.isValid
        ? (validation.actualRequestUrl ?? validation.normalizedBaseUrl)
        : null;
    final showKeySaved = _keyConfigured && !_clearApiKey;

    return AkDialog(
      title: _isNew ? '添加对话供应商' : '编辑对话供应商',
      subtitle: '每个供应商独立保存地址、协议、模型列表与 API Key。',
      size: AkDialogSize.lg,
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_isNew) _buildPresetBar(c),
            Text(
              '供应商名称',
              style: TextStyle(color: c.fgSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            AkInput(
              key: const Key('ai-provider-editor-name'),
              controller: _nameCtrl,
              hintText: '例如 OpenAI / 公司网关',
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AkSpacing.s3),
            _dialogLabel(
              c,
              '接口协议',
              help: _protocol.description,
            ),
            const SizedBox(height: 4),
            AkSelect<ChatApiProtocol>(
              key: const Key('ai-provider-editor-protocol'),
              value: _protocol,
              size: AkControlSize.sm,
              expand: true,
              items: [
                for (final protocol in ChatApiProtocol.values)
                  AkMenuEntry(value: protocol, label: protocol.label),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _protocol = value;
                  _urlCtrl.text = value.defaultBaseUrl;
                  _compat = const ChatApiCompat();
                  _anthropicVersionCtrl.text = _compat.anthropicVersion;
                  _maxOutputFieldCtrl.text = '';
                  _googleApiVersion = '';
                });
              },
            ),
            const SizedBox(height: AkSpacing.s3),
            Text(
              '服务 URL',
              style: TextStyle(color: c.fgSecondary, fontSize: 11),
            ),
            const SizedBox(height: 4),
            AkInput(
              key: const Key('ai-provider-editor-url'),
              controller: _urlCtrl,
              hintText: _protocol.defaultBaseUrl,
              errorText: _urlCtrl.text.trim().isNotEmpty && !validation.isValid
                  ? validation.error
                  : null,
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: AkSpacing.s1),
            if (validation.isValid && actualUrl != null)
              Text(
                '实际请求地址：$actualUrl',
                key: const Key('ai-provider-editor-actual-url'),
                style: TextStyle(color: c.fgSecondary, fontSize: 12),
              ),
            const SizedBox(height: AkSpacing.s2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '允许本地/局域网 http:// 地址',
                    style: TextStyle(color: c.fg, fontSize: 13),
                  ),
                ),
                AkSwitch(
                  key: const Key('ai-provider-editor-allow-lan'),
                  value: _allowLanHttp,
                  semanticLabel: '允许供应商使用局域网 HTTP',
                  onChanged: (value) => setState(() => _allowLanHttp = value),
                ),
              ],
            ),
            if (_allowLanHttp || validation.hasPlaintextWarning) ...[
              const SizedBox(height: AkSpacing.s2),
              AkNotice(
                key: const Key('ai-provider-editor-plaintext-warning'),
                text:
                    '已允许本地/局域网 http:// 明文连接：API Key 与对话内容将以明文传输，'
                    '仅建议在可信局域网中使用。'
                    '${validation.plaintextWarning != null ? '\n${validation.plaintextWarning}' : ''}',
                tone: AkNoticeTone.warning,
                icon: Icons.lock_open_outlined,
              ),
            ],
            const SizedBox(height: AkSpacing.s3),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: AkInput(
                    key: const Key('ai-provider-editor-api-key'),
                    controller: _apiKeyCtrl,
                    labelText: '独立 API Key',
                    hintText: showKeySaved
                        ? '已保存密钥，输入新密钥可替换'
                        : '输入该供应商的 API Key',
                    obscureText: true,
                    enabled: !_clearApiKey,
                    onChanged: (_) => setState(() {}),
                  ),
                ),
                const SizedBox(width: AkSpacing.s2),
                AkButton(
                  key: const Key('ai-provider-editor-clear-key'),
                  label: '清除密钥',
                  icon: Icons.key_off_outlined,
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: !_keyConfigured && _apiKeyCtrl.text.isEmpty
                      ? null
                      : () => setState(() {
                          _clearApiKey = true;
                          _apiKeyCtrl.clear();
                        }),
                ),
              ],
            ),
            if (showKeySaved || _clearApiKey) ...[
              const SizedBox(height: AkSpacing.s1),
              Align(
                alignment: Alignment.centerLeft,
                child: AkTag(
                  showKeySaved ? '已保存密钥' : '密钥将在保存后清除',
                  tone: showKeySaved
                      ? AkTagTone.successSoft
                      : AkTagTone.warningSoft,
                ),
              ),
            ],
            const SizedBox(height: AkSpacing.s4),
            AkAccordion(
              key: const Key('ai-provider-editor-models-section'),
              title: '模型与思考强度',
              subtitle: '添加或拉取模型列表，按需从 models.dev 拉取参数。',
              initiallyExpanded: true,
              children: [_buildModelSection(context, c)],
            ),
            const SizedBox(height: AkSpacing.s3),
            _buildCompatSection(c),
            if (_error != null && _error!.isNotEmpty) ...[
              const SizedBox(height: AkSpacing.s3),
              AkNotice(
                key: const Key('ai-provider-editor-error'),
                text: _error!,
                tone: AkNoticeTone.danger,
                icon: Icons.error_outline,
              ),
            ],
            const SizedBox(height: AkSpacing.s2),
          ],
        ),
      ),
      actions: [
        AkButton(
          key: const Key('ai-provider-editor-cancel'),
          label: '取消',
          variant: AkButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        AkButton(
          key: const Key('ai-provider-editor-save'),
          label: '仅保存',
          variant: AkButtonVariant.outline,
          loading: _saving,
          onPressed: _saving || _testing ? null : () => unawaited(_submitSave()),
        ),
        AkButton(
          key: const Key('ai-provider-editor-test-and-save'),
          label: '测试并保存',
          icon: Icons.science_outlined,
          variant: AkButtonVariant.primary,
          loading: _testing,
          onPressed: _saving || _testing
              ? null
              : () => unawaited(_submitTestAndSave()),
        ),
      ],
    );
  }
}

enum _ModelCapabilityKind { vision, thinking, tools }

/// 紧凑的模型能力图标徽章（仿 Cherry Studio 能力图标，遵循 Ak 直角与语义色令牌）。
class _ModelCapabilityBadge extends StatelessWidget {
  const _ModelCapabilityBadge.vision({super.key})
    : kind = _ModelCapabilityKind.vision,
      suffix = null;

  const _ModelCapabilityBadge.thinking({super.key, String? effort})
    : kind = _ModelCapabilityKind.thinking,
      suffix = effort;

  const _ModelCapabilityBadge.tools({super.key})
    : kind = _ModelCapabilityKind.tools,
      suffix = null;

  final _ModelCapabilityKind kind;
  final String? suffix;

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    final trimmedSuffix = suffix?.trim() ?? '';
    final (icon, fg, bg, border, tooltip) = switch (kind) {
      _ModelCapabilityKind.vision => (
        Icons.visibility_outlined,
        c.success,
        c.successBg,
        c.success.withValues(alpha: 0.30),
        '支持图片输入',
      ),
      _ModelCapabilityKind.thinking => (
        Icons.lightbulb_outline,
        c.accent,
        c.accentSubtle,
        c.accentMuted,
        trimmedSuffix.isEmpty ? '支持思考' : '支持思考（默认强度：$trimmedSuffix）',
      ),
      _ModelCapabilityKind.tools => (
        Icons.build_outlined,
        c.warning,
        c.warningBg,
        c.warning.withValues(alpha: 0.32),
        '支持工具调用',
      ),
    };
    final hasSuffix = trimmedSuffix.isNotEmpty;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        label: tooltip,
        child: Container(
          height: AkSizing.tagHeight,
          constraints: const BoxConstraints(minWidth: AkSizing.tagHeight),
          padding: EdgeInsets.symmetric(horizontal: hasSuffix ? 5 : 3),
          decoration: BoxDecoration(
            color: bg,
            border: Border.all(color: border),
            borderRadius: AkRadius.none,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 13, color: fg),
              if (hasSuffix) ...[
                const SizedBox(width: 3),
                Text(
                  trimmedSuffix,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: AkTypography.sans,
                    fontSize: AkTypography.overline,
                    fontWeight: FontWeight.w600,
                    color: fg,
                    height: 1.1,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}


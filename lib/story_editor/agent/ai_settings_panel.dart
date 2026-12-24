import 'dart:async';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show DiscoveredModelInfo;
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:material_ui/material_ui.dart';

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

/// 测试并保存对话配置时的回调。
typedef AiTestAndSaveCallback =
    FutureOr<void> Function(
      AiSettings settings, {
      String? chatApiKey,
      String? imageApiKey,
    });

/// 生成测试图时的回调（仅在二次确认后触发）。
typedef AiGenerateTestImageCallback =
    FutureOr<void> Function(AiSettings settings, {String? imageApiKey});

/// MCP 面板状态。
enum McpPanelStatus {
  notEnabled,
  enabled,
  clientConnected,
  projectAuthorized;

  String get label => switch (this) {
    notEnabled => '未启用',
    enabled => '已启用',
    clientConnected => '客户端已连接',
    projectAuthorized => '作品已授权',
  };
}

/// 已连接的 MCP 客户端展示模型。
class McpClientView {
  const McpClientView({
    required this.id,
    required this.name,
    this.connectedAtLabel,
  });

  final String id;
  final String name;
  final String? connectedAtLabel;
}

/// 已授权的 MCP 会话展示模型。
class McpSessionView {
  const McpSessionView({
    required this.id,
    required this.clientName,
    required this.permissionLevel,
    required this.scopeLabel,
    this.importDirCount = 0,
    this.allowImageReturn = false,
  });

  final String id;
  final String clientName;
  final SessionPermissionLevel permissionLevel;
  final String scopeLabel;
  final int importDirCount;
  final bool allowImageReturn;
}

/// MCP 配置展示模型：稳定绝对路径与可复制的 stdio JSON。
class McpConfigView {
  const McpConfigView({
    required this.executablePath,
    required this.stdioConfigJson,
    this.pairingTokenLabel,
  });

  final String executablePath;
  final String stdioConfigJson;
  final String? pairingTokenLabel;
}

/// 创作设置中嵌入的 AI 设置面板。
class AiSettingsPanel extends StatefulWidget {
  const AiSettingsPanel({
    super.key,
    required this.settings,
    required this.onChanged,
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
    this.onTestAndSave,
    this.generateTestImagePrompt,
    this.onGenerateTestImage,
    this.isDesktop = false,
    this.mcpStatus = McpPanelStatus.notEnabled,
    this.mcpConfig,
    this.mcpClients = const [],
    this.mcpSessions = const [],
    this.onMcpEnabledChanged,
    this.onCopyMcpConfig,
    this.onRefreshPairingToken,
    this.onStopAndTakeOverSession,
    this.onRevokeSession,
    this.onMcpSessionImageReturnChanged,
  });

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
  final AiTestAndSaveCallback? onTestAndSave;
  final String? generateTestImagePrompt;
  final AiGenerateTestImageCallback? onGenerateTestImage;
  final bool isDesktop;
  final McpPanelStatus mcpStatus;
  final McpConfigView? mcpConfig;
  final List<McpClientView> mcpClients;
  final List<McpSessionView> mcpSessions;
  final ValueChanged<bool>? onMcpEnabledChanged;
  final ValueChanged<String>? onCopyMcpConfig;
  final VoidCallback? onRefreshPairingToken;
  final ValueChanged<String>? onStopAndTakeOverSession;
  final ValueChanged<String>? onRevokeSession;
  final void Function(String sessionId, bool allowImageReturn)?
  onMcpSessionImageReturnChanged;

  @override
  State<AiSettingsPanel> createState() => _AiSettingsPanelState();
}

class _AiSettingsPanelState extends State<AiSettingsPanel> {
  static const _defaultTestPrompt = '一张简洁的测试图片：纯色背景上放置一个几何图形，用于验证图片生成接口连通性。';
  static const _contextWindowPresets = <({String label, int tokens})>[
    (label: '32K', tokens: 32000),
    (label: '64K', tokens: 64000),
    (label: '128K', tokens: 128000),
    (label: '200K', tokens: 200000),
    (label: '256K', tokens: 256000),
    (label: '1M', tokens: 1000000),
  ];

  late AiSettings _settings;
  late final TextEditingController _chatUrlCtrl;
  late final TextEditingController _chatModelCtrl;
  late final TextEditingController _chatKeyCtrl;
  late final TextEditingController _imageUrlCtrl;
  late final TextEditingController _imageModelCtrl;
  late final TextEditingController _imageKeyCtrl;
  bool _testing = false;
  bool _fetchingModels = false;
  bool _fetchingImageModels = false;
  bool _generatingTestImage = false;
  final Set<String> _expandedModelIds = <String>{};
  final Map<String, TextEditingController> _effortControllers =
      <String, TextEditingController>{};
  final Map<String, TextEditingController> _contextWindowControllers =
      <String, TextEditingController>{};
  final Map<String, String?> _contextWindowErrors = <String, String?>{};
  List<DiscoveredModelInfo> _discoveredModels = const <DiscoveredModelInfo>[];
  List<DiscoveredModelInfo> _imageDiscoveredModels =
      const <DiscoveredModelInfo>[];

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _chatUrlCtrl = TextEditingController(text: _settings.chat.baseUrl);
    _chatModelCtrl = TextEditingController(text: _settings.chat.modelId);
    _chatKeyCtrl = TextEditingController();
    _imageUrlCtrl = TextEditingController(text: _settings.image.baseUrl);
    _imageModelCtrl = TextEditingController(text: _settings.image.modelId);
    _imageKeyCtrl = TextEditingController();
    _discoveredModels = widget.chatDiscoveredModels;
    _imageDiscoveredModels = widget.imageDiscoveredModels;
    final activeId = _settings.chat.modelId.trim();
    if (activeId.isNotEmpty) _expandedModelIds.add(activeId);
  }

  @override
  void didUpdateWidget(covariant AiSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings != widget.settings) {
      final imageUrlChanged =
          _comparableImageBaseUrl(oldWidget.settings.image) !=
          _comparableImageBaseUrl(widget.settings.image);
      _settings = widget.settings;
      _syncController(_chatUrlCtrl, _settings.chat.baseUrl);
      _syncController(_chatModelCtrl, _settings.chat.modelId);
      _syncController(_imageUrlCtrl, _settings.image.baseUrl);
      _syncController(_imageModelCtrl, _settings.image.modelId);
      if (imageUrlChanged) {
        _imageDiscoveredModels = widget.imageDiscoveredModels;
      }
    }
    if (oldWidget.chatDiscoveredModels != widget.chatDiscoveredModels &&
        widget.chatDiscoveredModels.isNotEmpty) {
      _discoveredModels = widget.chatDiscoveredModels;
    }
    if (oldWidget.imageDiscoveredModels != widget.imageDiscoveredModels) {
      _imageDiscoveredModels = widget.imageDiscoveredModels;
    }
  }

  void _syncController(TextEditingController ctrl, String text) {
    if (ctrl.text != text) ctrl.text = text;
  }

  @override
  void dispose() {
    _chatUrlCtrl.dispose();
    _chatModelCtrl.dispose();
    _chatKeyCtrl.dispose();
    _imageUrlCtrl.dispose();
    _imageModelCtrl.dispose();
    _imageKeyCtrl.dispose();
    for (final controller in _effortControllers.values) {
      controller.dispose();
    }
    for (final controller in _contextWindowControllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  void _emit(AiSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
  }

  void _updateChat(AiChatConfig Function(AiChatConfig) update) {
    _emit(_settings.copyWith(chat: update(_settings.chat)));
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

  void _updateImage(AiImageConfig Function(AiImageConfig) update) {
    final nextImage = update(_settings.image);
    if (_comparableImageBaseUrl(_settings.image) !=
        _comparableImageBaseUrl(nextImage)) {
      _imageDiscoveredModels = const <DiscoveredModelInfo>[];
    }
    _emit(_settings.copyWith(image: nextImage));
  }

  void _updateMcp(McpServerConfig Function(McpServerConfig) update) {
    _emit(_settings.copyWith(mcp: update(_settings.mcp)));
  }

  List<DiscoveredModelInfo> get _mergedDiscoveredModels {
    final map = <String, DiscoveredModelInfo>{};
    for (final info in _discoveredModels) {
      if (info.id.trim().isNotEmpty) map[info.id.trim()] = info;
    }
    for (final info in widget.chatDiscoveredModels) {
      if (info.id.trim().isNotEmpty) map[info.id.trim()] = info;
    }
    for (final id in widget.chatModelCandidates) {
      final trimmed = id.trim();
      if (trimmed.isNotEmpty) {
        map.putIfAbsent(trimmed, () => DiscoveredModelInfo(id: trimmed));
      }
    }
    return map.values.toList(growable: false);
  }

  List<DiscoveredModelInfo> get _mergedImageDiscoveredModels {
    final map = <String, DiscoveredModelInfo>{};
    for (final info in _imageDiscoveredModels) {
      final trimmed = info.id.trim();
      if (trimmed.isNotEmpty) map[trimmed] = info;
    }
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
    return map.values.toList(growable: false);
  }

  DiscoveredModelInfo? _discoveredInfoFor(String modelId) {
    final trimmed = modelId.trim();
    for (final info in _mergedDiscoveredModels) {
      if (info.id == trimmed) return info;
    }
    return null;
  }

  AiModelProfile _buildDefaultProfile(String modelId) {
    final trimmed = modelId.trim();
    final discovered = _discoveredInfoFor(trimmed);
    return AiModelProfile(
      modelId: trimmed,
      displayName: discovered?.displayName ?? '',
      supportsVision: discovered?.supportsVision ?? true,
      supportsThinking: discovered?.supportsThinking ?? false,
    );
  }

  void _upsertModelProfile(
    AiModelProfile profile, {
    bool selectActive = false,
    bool expand = false,
  }) {
    final nextProfiles = Map<String, AiModelProfile>.from(
      _settings.chat.modelProfiles,
    )..[profile.modelId] = profile;
    if (expand) _expandedModelIds.add(profile.modelId);
    if (selectActive) _chatModelCtrl.text = profile.modelId;
    _updateChat(
      (s) => s.copyWith(
        modelId: selectActive ? profile.modelId : s.modelId,
        modelProfiles: Map<String, AiModelProfile>.unmodifiable(nextProfiles),
      ),
    );
  }

  void _removeModelProfile(String modelId) {
    final nextProfiles = Map<String, AiModelProfile>.from(
      _settings.chat.modelProfiles,
    )..remove(modelId);
    _expandedModelIds.remove(modelId);
    _updateChat(
      (s) => s.copyWith(
        modelProfiles: nextProfiles.isEmpty
            ? const <String, AiModelProfile>{}
            : Map<String, AiModelProfile>.unmodifiable(nextProfiles),
      ),
    );
  }

  TextEditingController _effortController(String modelId) =>
      _effortControllers.putIfAbsent(modelId, TextEditingController.new);

  /// 批量解析输入框内容（支持逗号、中文逗号与空白分隔）并合并去重。
  void _addReasoningEfforts(AiModelProfile profile, String raw) {
    final parts = raw.split(RegExp(r'[,，\s]+'));
    final merged = AiModelProfile.normalizeReasoningEfforts([
      ...profile.reasoningEfforts,
      ...parts,
    ]);
    _effortController(profile.modelId).clear();
    if (merged.length == profile.reasoningEfforts.length) return;
    _upsertModelProfile(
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
    _upsertModelProfile(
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

  void _setContextWindowTokens(AiModelProfile profile, int? tokens) {
    _contextWindowErrors.remove(profile.modelId);
    _contextWindowController(profile).text = tokens == null
        ? ''
        : AiModelProfile.formatContextWindowTokens(tokens);
    _upsertModelProfile(
      profile.copyWith(
        contextWindowTokens: tokens,
        clearContextWindowTokens: tokens == null,
      ),
      expand: true,
    );
  }

  void _applyContextWindowInput(AiModelProfile profile, String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      _setContextWindowTokens(profile, null);
      return;
    }
    final parsed = AiModelProfile.parseContextWindowTokens(trimmed);
    if (parsed == null) {
      setState(() {
        _contextWindowErrors[profile.modelId] =
            '无效的上下文上限，请输入正整数或带 k/m 后缀的数值';
      });
      return;
    }
    _setContextWindowTokens(profile, parsed);
  }

  void _addTypedModel() {
    final id = _chatModelCtrl.text.trim();
    if (id.isEmpty) return;
    final existing = _settings.chat.profileFor(id);
    if (existing != null) {
      setState(() => _expandedModelIds.add(id));
      if (_settings.chat.modelId != id) {
        _updateChat((s) => s.copyWith(modelId: id));
      }
      return;
    }
    _upsertModelProfile(
      _buildDefaultProfile(id),
      selectActive: true,
      expand: true,
    );
  }

  Future<void> _handleFetchModels() async {
    if (_fetchingModels || widget.onFetchChatModels == null) return;
    setState(() => _fetchingModels = true);
    List<DiscoveredModelInfo>? result;
    try {
      result = await widget.onFetchChatModels!(
        _settings,
        chatApiKey: _chatKeyCtrl.text.trim().isEmpty
            ? null
            : _chatKeyCtrl.text.trim(),
      );
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
    if (!mounted || result == null) return;
    setState(() => _discoveredModels = result!);
    if (result.isNotEmpty) {
      await _openModelPicker(result);
    }
  }

  Future<void> _openModelPicker(List<DiscoveredModelInfo> models) async {
    if (models.isEmpty || !mounted) return;
    final selection = await showAkDialog<_ModelPickerResult>(
      context: context,
      builder: (context) => _ModelPickerDialog(
        models: models,
        existingIds: _settings.chat.modelProfiles.keys.toSet(),
        activeModelId: _settings.chat.modelId.trim(),
      ),
    );
    if (selection == null || selection.selected.isEmpty || !mounted) return;
    final nextProfiles = Map<String, AiModelProfile>.from(
      _settings.chat.modelProfiles,
    );
    for (final info in selection.selected) {
      // 保留用户已手动调整过的模型配置，不因重新导入被覆盖。
      nextProfiles.putIfAbsent(
        info.id,
        () => AiModelProfile(
          modelId: info.id,
          displayName: info.displayName ?? '',
          supportsVision: info.supportsVision ?? true,
          supportsThinking: info.supportsThinking ?? false,
        ),
      );
    }
    final nextActiveId = selection.setFirstActive
        ? selection.selected.first.id
        : (_settings.chat.modelId.trim().isEmpty
              ? selection.selected.first.id
              : _settings.chat.modelId.trim());
    _chatModelCtrl.text = nextActiveId;
    if (selection.setFirstActive || selection.selected.length == 1) {
      _expandedModelIds.add(nextActiveId);
    }
    _updateChat(
      (s) => s.copyWith(
        modelId: nextActiveId,
        modelProfiles: Map<String, AiModelProfile>.unmodifiable(nextProfiles),
      ),
    );
  }

  Future<void> _handleFetchImageModels() async {
    if (_fetchingImageModels || widget.onFetchImageModels == null) return;
    setState(() => _fetchingImageModels = true);
    List<DiscoveredModelInfo>? result;
    try {
      result = await widget.onFetchImageModels!(
        _settings,
        imageApiKey: _imageKeyCtrl.text.trim().isEmpty
            ? null
            : _imageKeyCtrl.text.trim(),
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
        activeModelId: _settings.image.modelId.trim(),
      ),
    );
    if (selectedId == null || selectedId.trim().isEmpty || !mounted) return;
    final nextId = selectedId.trim();
    _imageModelCtrl.text = nextId;
    _updateImage((s) => s.copyWith(modelId: nextId));
  }

  Future<void> _handleTestAndSave() async {
    if (_testing) return;
    if (widget.onTestAndSave == null) return;
    setState(() => _testing = true);
    try {
      await widget.onTestAndSave!(
        _settings,
        chatApiKey: _chatKeyCtrl.text.trim().isEmpty
            ? null
            : _chatKeyCtrl.text.trim(),
        imageApiKey: _imageKeyCtrl.text.trim().isEmpty
            ? null
            : _imageKeyCtrl.text.trim(),
      );
      _chatKeyCtrl.clear();
      _imageKeyCtrl.clear();
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _handleGenerateTestImage() async {
    if (_generatingTestImage || widget.onGenerateTestImage == null) return;
    final prompt = (widget.generateTestImagePrompt ?? _defaultTestPrompt).trim();
    final host = _serviceHost(
      AiEndpointValidator.normalizeImageBaseUrl(
        _imageUrlCtrl.text.trim(),
        allowLanHttp: _settings.image.allowLanHttp,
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildChatSection(context, c),
        const SizedBox(height: AkSpacing.s4),
        _buildImageSection(context, c),
        if (widget.isDesktop) ...[
          const SizedBox(height: AkSpacing.s4),
          _buildMcpSection(context, c),
        ],
      ],
    );
  }

  Widget _sectionShell({
    required String title,
    required String subtitle,
    required List<Widget> children,
  }) {
    return AkCard(
      padding: const EdgeInsets.all(AkSpacing.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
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
          ...children,
        ],
      ),
    );
  }

  Widget _buildChatSection(BuildContext context, AkSemantic c) {
    final chat = _settings.chat;
    final validation = AiEndpointValidator.normalizeChatBaseUrl(
      _chatUrlCtrl.text.trim(),
      allowLanHttp: chat.allowLanHttp,
    );
    final actualUrl = validation.isValid
        ? (validation.actualRequestUrl ?? validation.normalizedBaseUrl)
        : null;
    final cache = chat.capabilityCache;
    return _sectionShell(
      title: '对话模型',
      subtitle: '用于内置 Agent 的对话、工具调用与理解参考图。',
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '启用内置 Agent 对话模型',
                style: TextStyle(color: c.fg, fontSize: 13),
              ),
            ),
            AkSwitch(
              key: const Key('ai-settings-chat-enabled'),
              value: chat.enabled,
              semanticLabel: '启用对话模型',
              onChanged: (value) => _updateChat((s) => s.copyWith(enabled: value)),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        AkInput(
          key: const Key('ai-settings-chat-url'),
          controller: _chatUrlCtrl,
          labelText: '服务 URL',
          hintText: 'https://api.openai.com/v1',
          onChanged: (value) =>
              _updateChat((s) => s.copyWith(baseUrl: value.trim())),
        ),
        const SizedBox(height: AkSpacing.s1),
        if (validation.isValid && actualUrl != null)
          Text(
            '实际请求地址：$actualUrl',
            key: const Key('ai-settings-chat-actual-url'),
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          )
        else if (validation.error != null)
          Text(
            '地址无效：${validation.error}',
            style: TextStyle(color: c.danger, fontSize: 12),
          ),
        if (chat.allowLanHttp || validation.hasPlaintextWarning) ...[
          const SizedBox(height: AkSpacing.s2),
          AkNotice(
            key: const Key('ai-settings-chat-plaintext-warning'),
            text:
                '已允许本地/局域网 http:// 明文连接：API Key 与对话内容将以明文传输，'
                '仅建议在可信局域网中使用。'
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
              key: const Key('ai-settings-chat-allow-lan'),
              value: chat.allowLanHttp,
              semanticLabel: '允许对话模型使用局域网 HTTP',
              onChanged: (value) => _updateChat(
                (s) => s.copyWith(allowLanHttp: value),
              ),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: AkInput(
                key: const Key('ai-settings-chat-api-key'),
                controller: _chatKeyCtrl,
                labelText: 'API Key',
                hintText: widget.chatApiKeyConfigured
                    ? '已保存密钥，输入新密钥可替换'
                    : '输入对话服务 API Key',
                obscureText: true,
              ),
            ),
            const SizedBox(width: AkSpacing.s2),
            AkButton(
              key: const Key('ai-settings-clear-chat-key'),
              label: '清除密钥',
              icon: Icons.key_off_outlined,
              variant: AkButtonVariant.outline,
              size: AkControlSize.sm,
              onPressed: widget.onClearChatApiKey,
            ),
          ],
        ),
        if (widget.chatApiKeyConfigured) ...[
          const SizedBox(height: AkSpacing.s1),
          const Align(
            alignment: Alignment.centerLeft,
            child: AkTag('对话密钥已保存', tone: AkTagTone.successSoft),
          ),
        ],
        const SizedBox(height: AkSpacing.s3),
        _buildModelConfigBlock(context, c, chat),
        const SizedBox(height: AkSpacing.s2),
        if (cache == null)
          Text(
            '尚未测试：保存并测试后会显示鉴权、工具调用与识图探测结果。',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          )
        else
          Wrap(
            key: const Key('ai-settings-chat-capabilities'),
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            children: [
              AkTag(
                cache.authOk ? '鉴权通过' : '鉴权失败',
                tone: cache.authOk ? AkTagTone.successSoft : AkTagTone.dangerSoft,
              ),
              AkTag(
                cache.toolsOk ? '支持工具调用' : '不支持工具调用',
                tone: cache.toolsOk ? AkTagTone.successSoft : AkTagTone.subtle,
              ),
              AkTag(
                cache.visionOk ? '支持识图' : '不支持识图',
                tone: cache.visionOk ? AkTagTone.successSoft : AkTagTone.subtle,
              ),
              if (chat.activeModelProfile != null &&
                  chat.activeModelProfile!.supportsVision != cache.visionOk)
                const AkTag('识图已由模型配置覆盖', tone: AkTagTone.accentSoft),
              if (cache.errorSummary != null)
                AkTag(cache.errorSummary!, tone: AkTagTone.warningSoft),
            ],
          ),
        const SizedBox(height: AkSpacing.s3),
        const AkNotice(
          text: '「测试并保存」会向上述对话服务发送一次测试请求，可能产生少量费用。',
          tone: AkNoticeTone.info,
          icon: Icons.info_outline,
        ),
        const SizedBox(height: AkSpacing.s2),
        Align(
          alignment: Alignment.centerLeft,
          child: AkButton(
            key: const Key('ai-settings-test-and-save'),
            label: '测试并保存',
            icon: Icons.science_outlined,
            variant: AkButtonVariant.primary,
            loading: _testing,
            onPressed: widget.onTestAndSave == null ? null : _handleTestAndSave,
          ),
        ),
      ],
    );
  }

  Widget _buildImageSection(BuildContext context, AkSemantic c) {
    final image = _settings.image;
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
    return _sectionShell(
      title: '图片生成（可选）',
      subtitle: '独立于对话服务，仅在确认提议卡后才会调用并可能产生费用。',
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '启用图片生成',
                style: TextStyle(color: c.fg, fontSize: 13),
              ),
            ),
            AkSwitch(
              key: const Key('ai-settings-image-enabled'),
              value: image.enabled,
              semanticLabel: '启用图片生成',
              onChanged: (value) =>
                  _updateImage((s) => s.copyWith(enabled: value)),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        Align(
          alignment: Alignment.centerLeft,
          child: AkTag(
            statusLabel,
            key: const Key('ai-settings-image-status'),
            tone: statusTone,
          ),
        ),
        const SizedBox(height: AkSpacing.s3),
        AkInput(
          key: const Key('ai-settings-image-url'),
          controller: _imageUrlCtrl,
          labelText: '图片服务 URL（独立）',
          hintText: 'https://api.openai.com/v1',
          onChanged: (value) =>
              _updateImage((s) => s.copyWith(baseUrl: value.trim())),
        ),
        const SizedBox(height: AkSpacing.s1),
        if (validation.isValid &&
            validation.generationsUrl != null &&
            validation.editsUrl != null)
          Column(
            key: const Key('ai-settings-image-actual-url'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '文生图：${validation.generationsUrl}',
                style: TextStyle(color: c.fgSecondary, fontSize: 12),
              ),
              Text(
                '参考图编辑：${validation.editsUrl}',
                style: TextStyle(color: c.fgSecondary, fontSize: 12),
              ),
            ],
          )
        else if (validation.error != null)
          Text(
            '地址无效：${validation.error}',
            style: TextStyle(color: c.danger, fontSize: 12),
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
        const SizedBox(height: AkSpacing.s2),
        Align(
          alignment: Alignment.centerLeft,
          child: AkTag(
            image.supportsEdits
                ? '支持 /images/edits（参考图编辑）'
                : '不支持 /images/edits，仅支持 /images/generations',
            tone: image.supportsEdits
                ? AkTagTone.successSoft
                : AkTagTone.warningSoft,
          ),
        ),
        const SizedBox(height: AkSpacing.s2),
        AkAccordion(
          key: const Key('ai-settings-image-advanced'),
          title: '高级参数',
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
        Align(
          alignment: Alignment.centerLeft,
          child: AkButton(
            key: const Key('ai-settings-generate-test-image'),
            label: '生成测试图',
            icon: Icons.image_outlined,
            variant: AkButtonVariant.outline,
            loading: _generatingTestImage,
            onPressed: (!image.enabled || widget.onGenerateTestImage == null)
                ? null
                : _handleGenerateTestImage,
          ),
        ),
        if (!image.enabled) ...[
          const SizedBox(height: AkSpacing.s1),
          Text(
            '请先启用图片生成后再生成测试图。',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
        ],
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

  Widget _buildModelConfigBlock(
    BuildContext context,
    AkSemantic c,
    AiChatConfig chat,
  ) {
    final discovered = _mergedDiscoveredModels;
    final profiles = chat.modelProfiles.values.toList(growable: false);
    final activeId = chat.modelId.trim();
    final hasUnlistedActive =
        activeId.isNotEmpty && !chat.modelProfiles.containsKey(activeId);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            final input = AkInput(
              key: const Key('ai-settings-chat-model'),
              controller: _chatModelCtrl,
              labelText: '当前模型 ID（可手填）',
              hintText: '例如 gpt-4o-mini',
              onChanged: (value) =>
                  _updateChat((s) => s.copyWith(modelId: value.trim())),
            );
            final actionButtons = Wrap(
              spacing: AkSpacing.s2,
              runSpacing: AkSpacing.s1,
              children: [
                AkButton(
                  key: const Key('ai-settings-fetch-models'),
                  label: '获取模型',
                  icon: Icons.cloud_download_outlined,
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  loading: _fetchingModels,
                  onPressed: widget.onFetchChatModels == null
                      ? null
                      : _handleFetchModels,
                ),
                AkButton(
                  key: const Key('ai-settings-add-model'),
                  label: '添加模型',
                  icon: Icons.add,
                  variant: AkButtonVariant.standard,
                  size: AkControlSize.sm,
                  onPressed: activeId.isEmpty ? null : _addTypedModel,
                ),
                if (discovered.isNotEmpty)
                  AkButton(
                    key: const Key('ai-settings-open-model-picker'),
                    label: '从列表选择（${discovered.length}）',
                    icon: Icons.view_list_outlined,
                    variant: AkButtonVariant.ghost,
                    size: AkControlSize.sm,
                    onPressed: () => unawaited(_openModelPicker(discovered)),
                  ),
              ],
            );
            if (constraints.maxWidth >= 560) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: input),
                      const SizedBox(width: AkSpacing.s2),
                      actionButtons,
                    ],
                  ),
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
        ),
        const SizedBox(height: AkSpacing.s3),
        Text(
          '模型列表与能力配置',
          style: TextStyle(
            color: c.fg,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '可为每个模型单独配置是否支持图片输入、是否支持思考及思考强度。默认允许发送图片。',
          style: TextStyle(color: c.fgSecondary, fontSize: 12),
        ),
        const SizedBox(height: AkSpacing.s2),
        if (profiles.isEmpty && !hasUnlistedActive)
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
        else ...[
          if (hasUnlistedActive)
            _buildModelProfileRow(
              context,
              c,
              AiModelProfile(
                modelId: activeId,
                supportsVision: chat.effectiveSupportsVision,
                supportsThinking: false,
              ),
              isActive: true,
              isPersisted: false,
              expanded: true,
            ),
          for (final profile in profiles)
            _buildModelProfileRow(
              context,
              c,
              profile,
              isActive: profile.modelId == activeId,
              isPersisted: true,
              expanded: _expandedModelIds.contains(profile.modelId),
            ),
        ],
      ],
    );
  }

  Widget _buildModelProfileRow(
    BuildContext context,
    AkSemantic c,
    AiModelProfile profile, {
    required bool isActive,
    required bool isPersisted,
    required bool expanded,
  }) {
    final modelId = profile.modelId;
    final header = InkWell(
      onTap: isPersisted
          ? () {
              setState(() {
                if (!_expandedModelIds.add(modelId)) {
                  _expandedModelIds.remove(modelId);
                }
              });
            }
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AkSpacing.s2,
          vertical: AkSpacing.s2,
        ),
        child: Row(
          children: [
            AkRadio<String>(
              value: modelId,
              groupValue: _settings.chat.modelId.trim(),
              onChanged: (value) {
                _chatModelCtrl.text = value;
                setState(() => _expandedModelIds.add(value));
                _updateChat((s) => s.copyWith(modelId: value));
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
                  if (profile.displayName.isNotEmpty)
                    Text(
                      profile.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: c.fgSecondary, fontSize: 11),
                    ),
                ],
              ),
            ),
            const SizedBox(width: AkSpacing.s1),
            Flexible(
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                alignment: WrapAlignment.end,
                children: [
                  if (isActive)
                    const AkTag('当前', tone: AkTagTone.accentSoft),
                  AkTag(
                    profile.supportsVision ? '图片' : '纯文本',
                    tone: profile.supportsVision
                        ? AkTagTone.successSoft
                        : AkTagTone.subtle,
                  ),
                  if (profile.supportsThinking)
                    AkTag(
                      profile.reasoningEffort.trim().isNotEmpty
                          ? '思考·${profile.reasoningEffort.trim()}'
                          : '思考',
                      tone: AkTagTone.accentSoft,
                    ),
                  AkTag(
                    key: Key('ai-model-profile-context-badge-$modelId'),
                    profile.contextWindowTokens == null
                        ? '上下文 默认 ${AiModelProfile.formatContextWindowTokens(AiModelProfile.defaultContextWindowTokens)}'
                        : '上下文 ${AiModelProfile.formatContextWindowTokens(profile.contextWindowTokens!)}',
                    tone: AkTagTone.subtle,
                  ),
                ],
              ),
            ),
            if (isPersisted) ...[
              const SizedBox(width: 4),
              AkIconButton(
                key: Key('ai-model-profile-expand-$modelId'),
                tooltip: expanded ? '收起模型配置' : '展开模型配置',
                size: AkControlSize.xs,
                icon: expanded
                    ? Icons.expand_less
                    : Icons.expand_more,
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
                onPressed: () => _removeModelProfile(modelId),
              ),
            ],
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
                          '支持图片输入',
                          style: TextStyle(color: c.fg, fontSize: 12),
                        ),
                      ),
                      AkSwitch(
                        key: Key('ai-model-profile-vision-$modelId'),
                        value: profile.supportsVision,
                        compact: true,
                        semanticLabel: '$modelId 支持图片输入',
                        onChanged: (value) => _upsertModelProfile(
                          profile.copyWith(supportsVision: value),
                          expand: true,
                        ),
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
                        onChanged: (value) => _upsertModelProfile(
                          profile.copyWith(supportsThinking: value),
                          expand: true,
                        ),
                      ),
                    ],
                  ),
                  if (profile.supportsThinking) ...[
                    const SizedBox(height: AkSpacing.s2),
                    Text(
                      '可用思考强度',
                      style: TextStyle(color: c.fgSecondary, fontSize: 11),
                    ),
                    const SizedBox(height: 4),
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
                    const SizedBox(height: AkSpacing.s1),
                    Text(
                      '填写服务商支持的思考强度取值（如 low、medium、high），可用逗号批量录入；不选则使用服务端默认。',
                      style: TextStyle(color: c.fgSecondary, fontSize: 11),
                    ),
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
                        _upsertModelProfile(
                          profile.copyWith(reasoningEffort: value),
                          expand: true,
                        );
                      },
                    ),
                  ],
                  const SizedBox(height: AkSpacing.s2),
                  Text(
                    '上下文上限',
                    style: TextStyle(color: c.fgSecondary, fontSize: 11),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: AkSpacing.s1,
                    runSpacing: AkSpacing.s1,
                    children: [
                      AkChip(
                        key: Key('ai-model-profile-context-default-$modelId'),
                        label: '默认',
                        selected: profile.contextWindowTokens == null,
                        onTap: () => _setContextWindowTokens(profile, null),
                      ),
                      for (final preset in _contextWindowPresets)
                        AkChip(
                          key: Key(
                            'ai-model-profile-context-${preset.label}-$modelId',
                          ),
                          label: preset.label,
                          selected: profile.contextWindowTokens == preset.tokens,
                          onTap: () =>
                              _setContextWindowTokens(profile, preset.tokens),
                        ),
                    ],
                  ),
                  const SizedBox(height: AkSpacing.s1),
                  Row(
                    children: [
                      Expanded(
                        child: AkInput(
                          key: Key('ai-model-profile-context-input-$modelId'),
                          controller: _contextWindowController(profile),
                          hintText: '自定义，如 150000 或 200k',
                          errorText: _contextWindowErrors[modelId],
                          compact: true,
                          onSubmitted: (value) =>
                              _applyContextWindowInput(profile, value),
                        ),
                      ),
                      const SizedBox(width: AkSpacing.s2),
                      AkButton(
                        key: Key('ai-model-profile-context-apply-$modelId'),
                        label: '应用',
                        size: AkControlSize.sm,
                        variant: AkButtonVariant.standard,
                        onPressed: () => _applyContextWindowInput(
                          profile,
                          _contextWindowController(profile).text,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AkSpacing.s1),
                  Text(
                    '留空默认 ${AiModelProfile.formatContextWindowTokens(AiModelProfile.defaultContextWindowTokens)}，达到上限 85% 时为模型折叠早期历史（完整对话日志仍保留）。',
                    style: TextStyle(color: c.fgSecondary, fontSize: 11),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMcpSection(BuildContext context, AkSemantic c) {
    final mcp = _settings.mcp;
    final config = widget.mcpConfig;
    final statusTone = switch (widget.mcpStatus) {
      McpPanelStatus.notEnabled => AkTagTone.subtle,
      McpPanelStatus.enabled => AkTagTone.accentSoft,
      McpPanelStatus.clientConnected => AkTagTone.accent,
      McpPanelStatus.projectAuthorized => AkTagTone.successSoft,
    };
    return _sectionShell(
      title: '外部 Agent（MCP）',
      subtitle: '允许桌面端外部 Agent 客户端通过本地 stdio 连接并访问工作副本。',
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '启用外部 Agent（MCP）',
                style: TextStyle(color: c.fg, fontSize: 13),
              ),
            ),
            AkSwitch(
              key: const Key('ai-settings-mcp-enabled'),
              value: mcp.enabled,
              semanticLabel: '启用外部 Agent（MCP）',
              onChanged: (value) {
                _updateMcp((s) => s.copyWith(enabled: value));
                widget.onMcpEnabledChanged?.call(value);
              },
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        Wrap(
          spacing: AkSpacing.s1,
          runSpacing: AkSpacing.s1,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('当前状态', style: TextStyle(fontSize: 12)),
            AkTag(
              widget.mcpStatus.label,
              key: const Key('ai-settings-mcp-status'),
              tone: statusTone,
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s3),
        if (config == null)
          AkNotice(
            text: '当前平台尚未生成 MCP 配置。',
            tone: AkNoticeTone.info,
            icon: Icons.info_outline,
          )
        else ...[
          Text(
            '可执行文件路径（稳定绝对路径）',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s1),
          SelectableText(
            config.executablePath,
            key: const Key('ai-settings-mcp-executable'),
            style: TextStyle(color: c.fg, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s2),
          Text(
            'stdio JSON 配置预览',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s1),
          Container(
            padding: const EdgeInsets.all(AkSpacing.s2),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border.all(color: c.borderSubtle),
            ),
            child: SelectableText(
              config.stdioConfigJson,
              key: const Key('ai-settings-mcp-config-json'),
              style: TextStyle(color: c.fg, fontSize: 12, height: 1.4),
            ),
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s1,
            children: [
              AkButton(
                key: const Key('ai-settings-mcp-copy-config'),
                label: '复制配置',
                icon: Icons.copy_outlined,
                size: AkControlSize.sm,
                variant: AkButtonVariant.primary,
                onPressed: widget.onCopyMcpConfig == null
                    ? null
                    : () => widget.onCopyMcpConfig!(config.stdioConfigJson),
              ),
              AkButton(
                key: const Key('ai-settings-mcp-refresh-token'),
                label: '刷新配对令牌',
                icon: Icons.refresh,
                size: AkControlSize.sm,
                variant: AkButtonVariant.outline,
                onPressed: widget.onRefreshPairingToken,
              ),
            ],
          ),
          if (config.pairingTokenLabel != null) ...[
            const SizedBox(height: AkSpacing.s2),
            Align(
              alignment: Alignment.centerLeft,
              child: AkTag(
                '配对令牌：${config.pairingTokenLabel}',
                tone: AkTagTone.subtle,
              ),
            ),
          ],
        ],
        const SizedBox(height: AkSpacing.s3),
        Text(
          '已连接客户端（${widget.mcpClients.length}）',
          style: TextStyle(
            color: c.fg,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AkSpacing.s1),
        if (widget.mcpClients.isEmpty)
          Text(
            '暂无已连接客户端。',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          )
        else
          for (final client in widget.mcpClients)
            Padding(
              padding: const EdgeInsets.only(bottom: AkSpacing.s1),
              child: Row(
                children: [
                  Icon(Icons.cable_outlined, size: 15, color: c.fgMuted),
                  const SizedBox(width: AkSpacing.s1),
                  Expanded(
                    child: Text(
                      '${client.name}'
                      '${client.connectedAtLabel != null ? ' · 连接于 ${client.connectedAtLabel}' : ''}',
                      key: Key('mcp-client-${client.id}'),
                      style: TextStyle(color: c.fg, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        const SizedBox(height: AkSpacing.s3),
        Text(
          '已授权会话（${widget.mcpSessions.length}）',
          style: TextStyle(
            color: c.fg,
            fontSize: 13,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AkSpacing.s1),
        if (widget.mcpSessions.isEmpty)
          Text(
            '暂无已授权会话。',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          )
        else
          for (final session in widget.mcpSessions)
            _buildMcpSession(context, c, session),
      ],
    );
  }

  Widget _buildMcpSession(
    BuildContext context,
    AkSemantic c,
    McpSessionView session,
  ) {
    final readOnly = session.permissionLevel == SessionPermissionLevel.readOnly;
    return Container(
      key: Key('mcp-session-${session.id}'),
      margin: const EdgeInsets.only(bottom: AkSpacing.s2),
      padding: const EdgeInsets.all(AkSpacing.s2),
      decoration: BoxDecoration(
        color: c.bgSurface2,
        border: Border.all(color: c.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: AkSpacing.s1,
            runSpacing: AkSpacing.s1,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                session.clientName,
                style: TextStyle(
                  color: c.fg,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              AkTag(
                readOnly ? '只读' : '可写',
                tone: readOnly ? AkTagTone.subtle : AkTagTone.warningSoft,
              ),
              AkTag(session.scopeLabel, tone: AkTagTone.outline),
            ],
          ),
          const SizedBox(height: AkSpacing.s1),
          Text(
            '导入目录数：${session.importDirCount}',
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
          ),
          const SizedBox(height: AkSpacing.s1),
          Row(
            children: [
              Expanded(
                child: Text(
                  '允许图片返回',
                  style: TextStyle(color: c.fg, fontSize: 12),
                ),
              ),
              AkSwitch(
                key: Key('mcp-session-image-return-${session.id}'),
                value: session.allowImageReturn,
                compact: true,
                semanticLabel: '允许会话 ${session.clientName} 返回图片',
                onChanged: widget.onMcpSessionImageReturnChanged == null
                    ? null
                    : (value) => widget.onMcpSessionImageReturnChanged!(
                        session.id,
                        value,
                      ),
              ),
            ],
          ),
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s1,
            children: [
              AkButton(
                key: Key('mcp-session-takeover-${session.id}'),
                label: '停止并接管',
                icon: Icons.pan_tool_outlined,
                size: AkControlSize.sm,
                variant: AkButtonVariant.outline,
                onPressed: widget.onStopAndTakeOverSession == null
                    ? null
                    : () => widget.onStopAndTakeOverSession!(session.id),
              ),
              AkButton(
                key: Key('mcp-session-revoke-${session.id}'),
                label: '撤销会话',
                icon: Icons.link_off,
                size: AkControlSize.sm,
                variant: AkButtonVariant.danger,
                onPressed: widget.onRevokeSession == null
                    ? null
                    : () => widget.onRevokeSession!(session.id),
              ),
            ],
          ),
        ],
      ),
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
                                Wrap(
                                  spacing: 4,
                                  runSpacing: 4,
                                  alignment: WrapAlignment.end,
                                  children: [
                                    if (exists)
                                      const AkTag(
                                        '已添加',
                                        tone: AkTagTone.outline,
                                      ),
                                    if (info.supportsVision == true)
                                      const AkTag(
                                        '图片',
                                        tone: AkTagTone.successSoft,
                                      )
                                    else if (info.supportsVision == false)
                                      const AkTag(
                                        '纯文本',
                                        tone: AkTagTone.subtle,
                                      ),
                                    if (info.supportsThinking == true)
                                      const AkTag(
                                        '思考',
                                        tone: AkTagTone.accentSoft,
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

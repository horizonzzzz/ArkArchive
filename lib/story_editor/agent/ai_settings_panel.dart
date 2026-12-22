import 'dart:async';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/shared/editor_refs.dart';
import 'package:material_ui/material_ui.dart';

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
    this.imageModelCandidates = const [],
    this.onClearChatApiKey,
    this.onClearImageApiKey,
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
  final List<String> imageModelCandidates;
  final VoidCallback? onClearChatApiKey;
  final VoidCallback? onClearImageApiKey;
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

  late AiSettings _settings;
  late final TextEditingController _chatUrlCtrl;
  late final TextEditingController _chatModelCtrl;
  late final TextEditingController _chatKeyCtrl;
  late final TextEditingController _imageUrlCtrl;
  late final TextEditingController _imageModelCtrl;
  late final TextEditingController _imageKeyCtrl;
  bool _testing = false;
  bool _generatingTestImage = false;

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
  }

  @override
  void didUpdateWidget(covariant AiSettingsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings != widget.settings) {
      _settings = widget.settings;
      _syncController(_chatUrlCtrl, _settings.chat.baseUrl);
      _syncController(_chatModelCtrl, _settings.chat.modelId);
      _syncController(_imageUrlCtrl, _settings.image.baseUrl);
      _syncController(_imageModelCtrl, _settings.image.modelId);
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
    super.dispose();
  }

  void _emit(AiSettings next) {
    setState(() => _settings = next);
    widget.onChanged(next);
  }

  void _updateChat(AiChatConfig Function(AiChatConfig) update) {
    _emit(_settings.copyWith(chat: update(_settings.chat)));
  }

  void _updateImage(AiImageConfig Function(AiImageConfig) update) {
    _emit(_settings.copyWith(image: update(_settings.image)));
  }

  void _updatePrivacy(AiPrivacyConfig Function(AiPrivacyConfig) update) {
    _emit(_settings.copyWith(privacy: update(_settings.privacy)));
  }

  void _updateMcp(McpServerConfig Function(McpServerConfig) update) {
    _emit(_settings.copyWith(mcp: update(_settings.mcp)));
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
        const SizedBox(height: AkSpacing.s4),
        _buildPrivacySection(context, c),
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
        if (widget.chatModelCandidates.length > 1) ...[
          AkSelect<String>(
            key: const Key('ai-settings-chat-model-select'),
            value: widget.chatModelCandidates.contains(chat.modelId)
                ? chat.modelId
                : null,
            items: [
              for (final model in widget.chatModelCandidates)
                AkMenuEntry(value: model, label: model),
            ],
            placeholder: '从候选模型中选择',
            expand: true,
            onChanged: (value) {
              if (value == null) return;
              _chatModelCtrl.text = value;
              _updateChat((s) => s.copyWith(modelId: value));
            },
          ),
          const SizedBox(height: AkSpacing.s2),
        ],
        AkInput(
          key: const Key('ai-settings-chat-model'),
          controller: _chatModelCtrl,
          labelText: '模型 ID（可手填）',
          hintText: '例如 gpt-4o-mini',
          onChanged: (value) =>
              _updateChat((s) => s.copyWith(modelId: value.trim())),
        ),
        const SizedBox(height: AkSpacing.s2),
        if (cache == null)
          Text(
            '尚未测试：保存并测试后会显示鉴权、工具调用与识图能力。',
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
    final actualUrl = validation.isValid
        ? (validation.actualRequestUrl ?? validation.normalizedBaseUrl)
        : null;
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
        if (validation.isValid && actualUrl != null)
          Text(
            '实际请求地址：$actualUrl',
            key: const Key('ai-settings-image-actual-url'),
            style: TextStyle(color: c.fgSecondary, fontSize: 12),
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
                    : '输入图片服务 API Key，留空则使用对话密钥',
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
        if (widget.imageModelCandidates.length > 1) ...[
          AkSelect<String>(
            key: const Key('ai-settings-image-model-select'),
            value: widget.imageModelCandidates.contains(image.modelId)
                ? image.modelId
                : null,
            items: [
              for (final model in widget.imageModelCandidates)
                AkMenuEntry(value: model, label: model),
            ],
            placeholder: '从候选模型中选择',
            expand: true,
            onChanged: (value) {
              if (value == null) return;
              _imageModelCtrl.text = value;
              _updateImage((s) => s.copyWith(modelId: value));
            },
          ),
          const SizedBox(height: AkSpacing.s2),
        ],
        AkInput(
          key: const Key('ai-settings-image-model'),
          controller: _imageModelCtrl,
          labelText: '图片模型 ID',
          hintText: '例如 gpt-image-1',
          onChanged: (value) =>
              _updateImage((s) => s.copyWith(modelId: value.trim())),
        ),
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

  Widget _buildPrivacySection(BuildContext context, AkSemantic c) {
    final privacy = _settings.privacy;
    final chatValidation = AiEndpointValidator.normalizeChatBaseUrl(
      _chatUrlCtrl.text.trim(),
      allowLanHttp: _settings.chat.allowLanHttp,
    );
    final imageValidation = AiEndpointValidator.normalizeImageBaseUrl(
      _imageUrlCtrl.text.trim(),
      allowLanHttp: _settings.image.allowLanHttp,
    );
    final chatHost = _serviceHost(chatValidation) ?? '未配置的对话服务';
    final imageHost = _serviceHost(imageValidation) ?? '未配置的图片服务';
    return _sectionShell(
      title: '隐私与图片外发',
      subtitle: '控制参考图、截图与生成结果是否可以发送到外部模型服务。',
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '允许向模型服务外发图片',
                style: TextStyle(color: c.fg, fontSize: 13),
              ),
            ),
            AkSwitch(
              key: const Key('ai-settings-allow-image-egress'),
              value: privacy.allowImageEgress,
              semanticLabel: '允许向模型服务外发图片',
              onChanged: (value) =>
                  _updatePrivacy((s) => s.copyWith(allowImageEgress: value)),
            ),
          ],
        ),
        const SizedBox(height: AkSpacing.s2),
        if (!privacy.allowImageEgress)
          const AkNotice(
            key: Key('ai-settings-egress-disabled-note'),
            text: '关闭后：将禁用视觉回传和 /images/edits，仅允许纯文生图（不发送任何图片）。',
            tone: AkNoticeTone.info,
            icon: Icons.visibility_off_outlined,
          )
        else
          AkNotice(
            text:
                '首次外发图片去向：对话图片将发送至 $chatHost，生图参考图将发送至 $imageHost。'
                '仅在确认提议卡后才会真正发送。',
            tone: AkNoticeTone.info,
            icon: Icons.privacy_tip_outlined,
          ),
        if (!privacy.firstSendNoticeAccepted) ...[
          const SizedBox(height: AkSpacing.s2),
          Align(
            alignment: Alignment.centerLeft,
            child: AkButton(
              key: const Key('ai-settings-ack-first-send'),
              label: '我已知晓首次外发提示',
              size: AkControlSize.sm,
              variant: AkButtonVariant.outline,
              onPressed: () => _updatePrivacy(
                (s) => s.copyWith(firstSendNoticeAccepted: true),
              ),
            ),
          ),
        ],
      ],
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

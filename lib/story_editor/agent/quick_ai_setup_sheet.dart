import 'dart:async';

import 'package:arknights_story_player/app/theme/ak_control_theme.dart';
import 'package:arknights_story_player/app/theme/components/components.dart';
import 'package:arknights_story_player/app/theme/tokens/tokens.dart';
import 'package:arknights_story_player/story_editor/agent/ai_settings.dart';
import 'package:arknights_story_player/story_editor/agent/chat_model_adapter.dart'
    show DiscoveredModelInfo, sanitizeAiText;
import 'package:arknights_story_player/story_editor/agent/provider_presets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// 快速配置验证并保存回调；返回 null 表示验证通过并已保存启用，否则返回脱敏错误提示。
typedef QuickAiSetupSubmitCallback =
    Future<String?> Function(
      AiChatProviderProfile provider, {
      required String apiKey,
    });

/// 快速配置弹窗中拉取平台实时 `/models` 列表的回调。
typedef QuickAiSetupFetchModelsCallback =
    Future<List<DiscoveredModelInfo>?> Function(
      AiChatProviderProfile provider, {
      String? apiKey,
    });

/// 面向非技术用户的精简对话模型配置弹窗（仅暴露 DeepSeek / Kimi / 智谱三家官方平台）。
///
/// 复用现有 `AiChatProviderProfile` 存储契约：选平台、粘贴 API Key、选模型，
/// 验证通过后自动启用 `chat.enabled` 并设为当前激活供应商。
class QuickAiSetupSheet extends StatefulWidget {
  const QuickAiSetupSheet({
    super.key,
    this.initialPresetId = 'deepseek',
    this.providerIdFactory,
    required this.onTestAndSave,
    this.onFetchModels,
    this.onOpenProSetup,
    this.onOpenExternalLink,
  });

  final String initialPresetId;
  final String Function(ProviderPreset preset)? providerIdFactory;
  final QuickAiSetupSubmitCallback onTestAndSave;
  final QuickAiSetupFetchModelsCallback? onFetchModels;
  final VoidCallback? onOpenProSetup;
  final FutureOr<void> Function(Uri uri)? onOpenExternalLink;

  /// 检测用户是否误把中转站网址或接口地址粘进了 API Key 输入框。
  static bool looksLikeUrlInput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return false;
    final lower = text.toLowerCase();
    if (lower.contains('http://') || lower.contains('https://')) return true;
    if (RegExp(
      r'(?:^|[\s/])[a-z0-9-]+(?:\.[a-z0-9-]+)+\.(?:com|cn|ai|io|net|org|pro|top|xyz|dev|app|cc|me|co)(?:/|:|\s|$)',
      caseSensitive: false,
    ).hasMatch(lower)) {
      return true;
    }
    if (RegExp(r'/v\d+(?:/|$)', caseSensitive: false).hasMatch(lower)) {
      return true;
    }
    return false;
  }

  /// 规范化粘贴的 API Key（自动去掉常见复制自带的 `Bearer ` 前缀与首尾空白）。
  static String normalizePastedApiKey(String raw) {
    var trimmed = raw.trim();
    if (trimmed.toLowerCase().startsWith('bearer ')) {
      trimmed = trimmed.substring(7).trim();
    }
    return trimmed;
  }

  @override
  State<QuickAiSetupSheet> createState() => _QuickAiSetupSheetState();
}

class _QuickAiSetupSheetState extends State<QuickAiSetupSheet> {
  late final TextEditingController _apiKeyCtrl;
  late ProviderPreset _selectedPreset;
  late String _selectedModelId;
  final Map<String, List<AiModelProfile>> _modelsByPreset =
      <String, List<AiModelProfile>>{};
  bool _obscureKey = true;
  bool _modelMenuOpen = false;
  bool _fetchingModels = false;
  bool _submitting = false;
  String? _error;
  String? _modelStatusHint;

  @override
  void initState() {
    super.initState();
    _apiKeyCtrl = TextEditingController();
    _selectedPreset = _resolveInitialPreset(widget.initialPresetId);
    for (final preset in kQuickSetupProviderPresets) {
      _modelsByPreset[preset.id] = List<AiModelProfile>.from(
        preset.defaultModelProfiles,
      );
    }
    _selectedModelId = _defaultModelIdFor(_selectedPreset);
  }

  @override
  void dispose() {
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  ProviderPreset _resolveInitialPreset(String id) {
    for (final preset in kQuickSetupProviderPresets) {
      if (preset.id == id) return preset;
    }
    return kQuickSetupProviderPresets.first;
  }

  String _defaultModelIdFor(ProviderPreset preset) {
    if (preset.defaultModelId.trim().isNotEmpty) {
      return preset.defaultModelId.trim();
    }
    final list = _modelsByPreset[preset.id] ?? preset.defaultModelProfiles;
    return list.isNotEmpty ? list.first.modelId : '';
  }

  List<AiModelProfile> get _currentModels =>
      _modelsByPreset[_selectedPreset.id] ??
      _selectedPreset.defaultModelProfiles;

  AiModelProfile? get _selectedModelProfile {
    for (final item in _currentModels) {
      if (item.modelId == _selectedModelId) return item;
    }
    if (_selectedModelId.trim().isEmpty) return null;
    return _selectedPreset.buildModelProfile(_selectedModelId);
  }

  String get _normalizedKey =>
      QuickAiSetupSheet.normalizePastedApiKey(_apiKeyCtrl.text);

  bool get _looksLikeUrl =>
      QuickAiSetupSheet.looksLikeUrlInput(_apiKeyCtrl.text);

  bool get _canSubmit =>
      !_submitting &&
      !_fetchingModels &&
      _normalizedKey.isNotEmpty &&
      !_looksLikeUrl &&
      _selectedModelId.trim().isNotEmpty;

  String _shortPlatformName(ProviderPreset preset) => switch (preset.id) {
    'deepseek' => 'DeepSeek',
    'moonshot' => 'Kimi',
    'zhipu' => '智谱 GLM',
    _ => preset.name,
  };

  AiChatProviderProfile _buildDraftProvider() {
    final providerId =
        widget.providerIdFactory?.call(_selectedPreset) ?? _selectedPreset.id;
    final profiles = <String, AiModelProfile>{};
    for (final item in _selectedPreset.defaultModelProfiles) {
      profiles[item.modelId] = item;
    }
    final selected = _selectedModelProfile;
    if (selected != null && selected.modelId.trim().isNotEmpty) {
      profiles[selected.modelId] = selected;
    }
    return AiChatProviderProfile(
      id: providerId,
      name: _selectedPreset.name,
      protocol: _selectedPreset.protocol,
      presetId: _selectedPreset.id,
      baseUrl: _selectedPreset.baseUrl,
      allowLanHttp: _selectedPreset.requiresLanHttp,
      activeModelId: _selectedModelId.trim(),
      modelProfiles: Map<String, AiModelProfile>.unmodifiable(profiles),
      compat: _selectedPreset.compat,
    );
  }

  void _selectPreset(ProviderPreset preset) {
    if (preset.id == _selectedPreset.id) return;
    setState(() {
      _selectedPreset = preset;
      _selectedModelId = _defaultModelIdFor(preset);
      _modelMenuOpen = false;
      _error = null;
      _modelStatusHint = null;
    });
  }

  Future<void> _openExternalUrl(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return;
    final customHandler = widget.onOpenExternalLink;
    if (customHandler != null) {
      await customHandler(uri);
      return;
    }
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) {
        setState(() => _error = '无法打开外部链接，请手动访问：$rawUrl');
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error = '无法打开外部链接，请手动访问：$rawUrl');
      }
    }
  }

  Future<void> _refreshModels() async {
    if (_fetchingModels || widget.onFetchModels == null) return;
    if (_looksLikeUrl) return;
    final key = _normalizedKey;
    if (key.isEmpty) {
      setState(() => _error = '请先粘贴 API Key，再刷新可用模型列表。');
      return;
    }
    setState(() {
      _fetchingModels = true;
      _error = null;
      _modelStatusHint = null;
    });
    List<DiscoveredModelInfo>? discovered;
    try {
      discovered = await widget.onFetchModels!(
        _buildDraftProvider(),
        apiKey: key,
      );
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = sanitizeAiText(
            error.toString(),
            key,
            protocol: _selectedPreset.protocol,
          );
        });
      }
      return;
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
    if (!mounted) return;
    if (discovered == null || discovered.isEmpty) {
      setState(() => _modelStatusHint = '未拉取到额外模型，可直接使用内置推荐列表。');
      return;
    }
    // 保留内置精简快照排在前面，附带服务端返回的其他可用模型。
    final merged = <String, AiModelProfile>{};
    for (final curated in _selectedPreset.defaultModelProfiles) {
      merged[curated.modelId] = curated;
    }
    for (final info in discovered) {
      final id = info.id.trim();
      if (id.isEmpty) continue;
      merged.putIfAbsent(
        id,
        () => _selectedPreset.buildModelProfile(id, discovered: info),
      );
    }
    final list = merged.values.toList(growable: false);
    setState(() {
      _modelsByPreset[_selectedPreset.id] = list;
      if (!merged.containsKey(_selectedModelId) && list.isNotEmpty) {
        _selectedModelId = list.first.modelId;
      }
      _modelMenuOpen = true;
      _modelStatusHint = '已同步 ${discovered!.length} 个平台模型。';
    });
  }

  Future<void> _submit() async {
    if (!_canSubmit) return;
    final key = _normalizedKey;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final error = await widget.onTestAndSave(
        _buildDraftProvider(),
        apiKey: key,
      );
      if (!mounted) return;
      if (error == null) {
        Navigator.of(context).pop(true);
      } else {
        setState(() {
          _error = sanitizeAiText(
            error,
            key,
            protocol: _selectedPreset.protocol,
          );
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = sanitizeAiText(
            error.toString(),
            key,
            protocol: _selectedPreset.protocol,
          );
        });
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _switchToProSetup() {
    final handler = widget.onOpenProSetup;
    Navigator.of(context).pop(false);
    handler?.call();
  }

  Widget _visionTag(AiModelProfile profile) => AkTag(
    profile.supportsVision ? '支持图片' : '纯文本',
    key: Key('quick-ai-model-vision-${profile.modelId}'),
    icon: profile.supportsVision ? Icons.visibility_outlined : null,
    tone: profile.supportsVision ? AkTagTone.successSoft : AkTagTone.subtle,
  );

  Widget _buildPlatformSelector(AkSemantic c) {
    final presets = kQuickSetupProviderPresets;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '1. 选择平台',
          style: TextStyle(
            color: c.fgSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: AkSpacing.s2),
        Row(
          children: [
            for (var i = 0; i < presets.length; i++) ...[
              if (i > 0) const SizedBox(width: AkSpacing.s2),
              Expanded(
                child: AkCard(
                  key: Key('quick-ai-platform-${presets[i].id}'),
                  selected: presets[i].id == _selectedPreset.id,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AkSpacing.s2,
                    vertical: AkSpacing.s2,
                  ),
                  onTap: () => _selectPreset(presets[i]),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _shortPlatformName(presets[i]),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        presets[i].id == 'deepseek' ? '推荐 · 有教程' : '官方直连',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: c.fgMuted, fontSize: 11),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
        if (_selectedPreset.tutorialUrl != null ||
            _selectedPreset.consoleUrl != null) ...[
          const SizedBox(height: AkSpacing.s2),
          Wrap(
            spacing: AkSpacing.s2,
            runSpacing: AkSpacing.s1,
            children: [
              if (_selectedPreset.tutorialUrl != null)
                AkButton(
                  key: const Key('quick-ai-setup-tutorial'),
                  label: _selectedPreset.tutorialLabel ?? '看教程',
                  icon: Icons.play_circle_outline,
                  variant: AkButtonVariant.outline,
                  size: AkControlSize.sm,
                  onPressed: () =>
                      unawaited(_openExternalUrl(_selectedPreset.tutorialUrl!)),
                ),
              if (_selectedPreset.consoleUrl != null)
                AkButton(
                  key: const Key('quick-ai-setup-console'),
                  label: '打开控制台获取 Key',
                  icon: Icons.open_in_new,
                  variant: AkButtonVariant.ghost,
                  size: AkControlSize.sm,
                  onPressed: () =>
                      unawaited(_openExternalUrl(_selectedPreset.consoleUrl!)),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildModelSelector(AkSemantic c) {
    final models = _currentModels;
    final selected = _selectedModelProfile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '3. 选择模型',
                style: TextStyle(
                  color: c.fgSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (widget.onFetchModels != null)
              AkButton(
                key: const Key('quick-ai-setup-refresh-models'),
                label: '刷新模型',
                icon: Icons.refresh,
                variant: AkButtonVariant.ghost,
                size: AkControlSize.xs,
                loading: _fetchingModels,
                onPressed: _fetchingModels
                    ? null
                    : () => unawaited(_refreshModels()),
              ),
          ],
        ),
        const SizedBox(height: AkSpacing.s1),
        GestureDetector(
          key: const Key('quick-ai-setup-model-trigger'),
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _modelMenuOpen = !_modelMenuOpen),
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AkSpacing.s3,
              vertical: AkSpacing.s2,
            ),
            decoration: BoxDecoration(
              color: c.bgSurface2,
              border: Border.all(
                color: _modelMenuOpen ? c.accent : c.borderStrong,
              ),
              borderRadius: AkRadius.none,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        selected?.modelId ?? '请选择模型',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (selected != null &&
                          selected.displayName.isNotEmpty &&
                          selected.displayName != selected.modelId)
                        Text(
                          selected.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: c.fgMuted, fontSize: 11),
                        ),
                    ],
                  ),
                ),
                if (selected != null) ...[
                  const SizedBox(width: AkSpacing.s2),
                  _visionTag(selected),
                ],
                const SizedBox(width: AkSpacing.s1),
                Icon(
                  _modelMenuOpen ? Icons.expand_less : Icons.expand_more,
                  size: 18,
                  color: c.fgMuted,
                ),
              ],
            ),
          ),
        ),
        if (_modelMenuOpen)
          Container(
            key: const Key('quick-ai-setup-model-list'),
            decoration: BoxDecoration(
              color: c.bgSurface,
              border: Border(
                left: BorderSide(color: c.accent),
                right: BorderSide(color: c.accent),
                bottom: BorderSide(color: c.accent),
              ),
            ),
            constraints: const BoxConstraints(maxHeight: 220),
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: models.length,
              separatorBuilder: (_, _) => const AkDivider(),
              itemBuilder: (context, index) {
                final item = models[index];
                final isSelected = item.modelId == _selectedModelId;
                return GestureDetector(
                  key: Key('quick-ai-model-option-${item.modelId}'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() {
                    _selectedModelId = item.modelId;
                    _modelMenuOpen = false;
                  }),
                  child: Container(
                    color: isSelected ? c.accentSubtle : Colors.transparent,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AkSpacing.s3,
                      vertical: AkSpacing.s2,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          isSelected
                              ? Icons.radio_button_checked
                              : Icons.radio_button_off,
                          size: 16,
                          color: isSelected ? c.accent : c.fgMuted,
                        ),
                        const SizedBox(width: AkSpacing.s2),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                item.modelId,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: c.fg,
                                  fontSize: 12.5,
                                  fontWeight: isSelected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                              if (item.displayName.isNotEmpty &&
                                  item.displayName != item.modelId)
                                Text(
                                  item.displayName,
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
                        const SizedBox(width: AkSpacing.s2),
                        Wrap(
                          spacing: 4,
                          runSpacing: 4,
                          children: [
                            AkTag(
                              item.supportsVision ? '支持图片' : '纯文本',
                              key: Key(
                                'quick-ai-model-option-vision-${item.modelId}',
                              ),
                              icon: item.supportsVision
                                  ? Icons.visibility_outlined
                                  : null,
                              tone: item.supportsVision
                                  ? AkTagTone.successSoft
                                  : AkTagTone.subtle,
                            ),
                            if (item.supportsThinking &&
                                item.reasoningEfforts.isNotEmpty)
                              const AkTag(
                                '思考',
                                icon: Icons.lightbulb_outline,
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
        if (_modelStatusHint != null) ...[
          const SizedBox(height: AkSpacing.s1),
          Text(
            _modelStatusHint!,
            style: TextStyle(color: c.fgMuted, fontSize: 11),
          ),
        ],
        if (selected != null && !selected.supportsVision) ...[
          const SizedBox(height: AkSpacing.s1),
          Text(
            '当前所选为纯文本模型，暂不支持图片输入；如需识图可切换标注「支持图片」的模型。',
            style: TextStyle(color: c.fgMuted, fontSize: 11),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = AkControlTheme.colorsOf(context);
    return AkDialog(
      title: '快速配置对话模型',
      subtitle: '选平台、填 API Key、选模型，验证通过即自动启用。',
      size: AkDialogSize.md,
      content: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildPlatformSelector(c),
            const SizedBox(height: AkSpacing.s3),
            Text(
              '2. 填写 API Key',
              style: TextStyle(
                color: c.fgSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: AkSpacing.s1),
            AkInput(
              key: const Key('quick-ai-setup-api-key'),
              controller: _apiKeyCtrl,
              hintText: '粘贴 ${_shortPlatformName(_selectedPreset)} 的 API Key',
              obscureText: _obscureKey,
              suffix: AkIconButton(
                icon: _obscureKey
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: AkControlSize.xs,
                tooltip: _obscureKey ? '显示密钥' : '隐藏密钥',
                onPressed: () => setState(() => _obscureKey = !_obscureKey),
              ),
              onChanged: (_) => setState(() => _error = null),
              onSubmitted: (_) {
                if (_canSubmit) unawaited(_submit());
              },
            ),
            if (_looksLikeUrl) ...[
              const SizedBox(height: AkSpacing.s2),
              AkNotice(
                key: const Key('quick-ai-setup-url-hint'),
                tone: AkNoticeTone.info,
                icon: Icons.swap_horiz,
                text: '检测到网址，中转站或自定义接口请前往「专业配置」。',
                trailing: widget.onOpenProSetup == null
                    ? null
                    : AkButton(
                        key: const Key('quick-ai-setup-url-go-pro'),
                        label: '专业配置',
                        variant: AkButtonVariant.outline,
                        size: AkControlSize.xs,
                        onPressed: _switchToProSetup,
                      ),
              ),
            ],
            const SizedBox(height: AkSpacing.s3),
            _buildModelSelector(c),
            const SizedBox(height: AkSpacing.s3),
            Row(
              children: [
                Icon(Icons.lock_outline, size: 13, color: c.fgMuted),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '密钥仅加密保存在本机，费用直接由官方平台结算。',
                    style: TextStyle(color: c.fgMuted, fontSize: 11),
                  ),
                ),
              ],
            ),
            if (_error != null && _error!.isNotEmpty) ...[
              const SizedBox(height: AkSpacing.s3),
              AkNotice(
                key: const Key('quick-ai-setup-error'),
                tone: AkNoticeTone.danger,
                text: _error!,
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (widget.onOpenProSetup != null)
          AkButton(
            key: const Key('quick-ai-setup-pro'),
            label: '专业配置',
            icon: Icons.tune,
            variant: AkButtonVariant.ghost,
            size: AkControlSize.sm,
            onPressed: _submitting ? null : _switchToProSetup,
          ),
        AkButton(
          key: const Key('quick-ai-setup-cancel'),
          label: '取消',
          variant: AkButtonVariant.ghost,
          size: AkControlSize.sm,
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).pop(false),
        ),
        AkButton(
          key: const Key('quick-ai-setup-submit'),
          label: '验证并启用',
          icon: Icons.check,
          variant: AkButtonVariant.primary,
          size: AkControlSize.sm,
          loading: _submitting,
          onPressed: _canSubmit ? () => unawaited(_submit()) : null,
        ),
      ],
    );
  }
}

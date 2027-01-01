import 'ai_settings.dart';
import 'chat_model_adapter.dart' show DiscoveredModelInfo;

/// 供应商预设分组，仅用于设置页排序和展示。
enum ProviderPresetGroup { official, aggregator, localCustom }

/// 可直接使用的对话供应商预设。
class ProviderPreset {
  const ProviderPreset({
    required this.id,
    required this.name,
    required this.description,
    required this.protocol,
    required this.group,
    required this.baseUrl,
    this.defaultModelId = '',
    this.sampleModels = const <String>[],
    this.defaultModelProfiles = const <AiModelProfile>[],
    this.requiresLanHttp = false,
    this.compat = const ChatApiCompat(),
    this.quickSetup = false,
    this.quickSetupOrder = 999,
    this.tutorialUrl,
    this.tutorialLabel,
    this.consoleUrl,
    this.modelsDevProviderId,
  });

  final String id;
  final String name;
  final String description;
  final ChatApiProtocol protocol;
  final ProviderPresetGroup group;
  final String baseUrl;
  final String defaultModelId;
  final List<String> sampleModels;

  /// 内置精简模型画像（仅 DeepSeek / Kimi / 智谱等快捷配置平台预置，其余留给专业配置按需拉取）。
  final List<AiModelProfile> defaultModelProfiles;
  final bool requiresLanHttp;
  final ChatApiCompat compat;

  /// 是否在面向新手的「快速配置」弹窗中展示。
  final bool quickSetup;

  /// 快速配置中的平台排序（越小越靠前）。
  final int quickSetupOrder;

  /// 视频或图文教程外链（可选）。
  final String? tutorialUrl;

  /// 教程按钮文案（可选）。
  final String? tutorialLabel;

  /// 官方平台 API Key 管理控制台外链（可选）。
  final String? consoleUrl;

  /// `models.dev/api.json` 中对应的 provider key，用于优先精准匹配。
  final String? modelsDevProviderId;

  /// 按模型 ID 查找预设内置画像（支持大小写与 `vendor/model` 前缀归一化）。
  AiModelProfile? defaultProfileFor(String modelId) {
    final trimmed = modelId.trim();
    if (trimmed.isEmpty || defaultModelProfiles.isEmpty) return null;
    for (final profile in defaultModelProfiles) {
      if (profile.modelId == trimmed) return profile;
    }
    final lower = trimmed.toLowerCase();
    for (final profile in defaultModelProfiles) {
      if (profile.modelId.toLowerCase() == lower) return profile;
    }
    final slash = lower.lastIndexOf('/');
    if (slash != -1 && slash + 1 < lower.length) {
      final tail = lower.substring(slash + 1);
      for (final profile in defaultModelProfiles) {
        if (profile.modelId.toLowerCase() == tail) return profile;
      }
    }
    return null;
  }

  /// 生成某模型 ID 的初始画像：优先命中内置精简快照，其次结合 `/models` 发现结果。
  AiModelProfile buildModelProfile(
    String modelId, {
    DiscoveredModelInfo? discovered,
  }) {
    final trimmed = modelId.trim();
    final curated = defaultProfileFor(trimmed);
    if (curated != null) {
      return curated.copyWith(
        modelId: trimmed,
        displayName: curated.displayName.isNotEmpty
            ? curated.displayName
            : (discovered?.displayName ?? ''),
        contextWindowTokens:
            curated.contextWindowTokens ?? discovered?.contextWindowTokens,
      );
    }
    return AiModelProfile(
      modelId: trimmed,
      displayName: discovered?.displayName ?? '',
      supportsVision: discovered?.supportsVision ?? true,
      supportsThinking: discovered?.supportsThinking ?? false,
      contextWindowTokens: discovered?.contextWindowTokens,
    );
  }

  AiChatProviderProfile toProviderProfile({
    String? profileId,
    bool includeDefaultModels = false,
    String? activeModelId,
  }) {
    final resolvedActive = (activeModelId ?? defaultModelId).trim();
    final profiles = <String, AiModelProfile>{};
    if (includeDefaultModels) {
      for (final item in defaultModelProfiles) {
        profiles[item.modelId] = item;
      }
      if (resolvedActive.isNotEmpty && !profiles.containsKey(resolvedActive)) {
        profiles[resolvedActive] = buildModelProfile(resolvedActive);
      }
    }
    return AiChatProviderProfile(
      id: profileId ?? id,
      name: name,
      protocol: protocol,
      presetId: id,
      baseUrl: baseUrl,
      allowLanHttp: requiresLanHttp,
      activeModelId: resolvedActive,
      modelProfiles: Map<String, AiModelProfile>.unmodifiable(profiles),
      compat: compat,
    );
  }
}

/// DeepSeek 精简内置模型快照（已按 models.dev/api.json 与官方接口核对）。
const List<AiModelProfile> _kDeepSeekDefaultModels = <AiModelProfile>[
  AiModelProfile(
    modelId: 'deepseek-flash',
    displayName: 'DeepSeek V4.1 Flash',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 393216,
  ),
  AiModelProfile(
    modelId: 'deepseek-v4-pro',
    displayName: 'DeepSeek V4 Pro',
    supportsVision: false,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 393216,
  ),
];

/// Kimi / Moonshot 精简内置模型快照（已按 models.dev/api.json 核对）。
const List<AiModelProfile> _kMoonshotDefaultModels = <AiModelProfile>[
  AiModelProfile(
    modelId: 'kimi-k3.2-flash',
    displayName: 'Kimi K3.2 Flash',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'medium', 'high', 'xhigh', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 1048576,
  ),
  AiModelProfile(
    modelId: 'kimi-k3.1-pro',
    displayName: 'Kimi K3.1 Pro',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 1048576,
  ),
  AiModelProfile(
    modelId: 'kimi-k3.1-pro-highspeed',
    displayName: 'Kimi K3.1 Pro Highspeed',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 1048576,
  ),
  AiModelProfile(
    modelId: 'kimi-k3',
    displayName: 'Kimi K3',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1048576,
    maxOutputTokens: 1048576,
  ),
];

/// 智谱 GLM 精简内置模型快照（已按 models.dev/api.json 核对）。
const List<AiModelProfile> _kZhipuDefaultModels = <AiModelProfile>[
  AiModelProfile(
    modelId: 'glm-5.4',
    displayName: 'GLM-5.4',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1000000,
    maxOutputTokens: 131072,
  ),
  AiModelProfile(
    modelId: 'glm-5.3-flash',
    displayName: 'GLM-5.3-Flash',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1000000,
    maxOutputTokens: 131072,
  ),
  AiModelProfile(
    modelId: 'glm-5.3-flashx',
    displayName: 'GLM-5.3-FlashX',
    supportsVision: true,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1000000,
    maxOutputTokens: 131072,
  ),
  AiModelProfile(
    modelId: 'glm-5.3',
    displayName: 'GLM-5.3',
    supportsVision: false,
    supportsThinking: true,
    reasoningEfforts: <String>['low', 'high', 'max'],
    contextWindowTokens: 1000000,
    maxOutputTokens: 131072,
  ),
];

/// DeepSeek 注册、充值与 API Key 获取视频教程链接（B 站）。
const String kDeepSeekTutorialUrl =
    'https://www.bilibili.com/video/BV1cAsD66E7D';

/// 内置供应商目录。顺序即专业配置中的推荐顺序。
const List<ProviderPreset> kChatProviderPresets = <ProviderPreset>[
  ProviderPreset(
    id: 'openai',
    name: 'OpenAI',
    description: 'OpenAI 官方 Chat Completions 接口，也适用于大多数兼容网关。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.openai.com/v1',
    defaultModelId: 'gpt-4.1',
    sampleModels: ['gpt-4.1', 'gpt-4o', 'gpt-4.1-mini'],
    modelsDevProviderId: 'openai',
  ),
  ProviderPreset(
    id: 'openai_responses',
    name: 'OpenAI Responses',
    description: 'OpenAI 官方 Responses 接口，支持推理强度等新参数。',
    protocol: ChatApiProtocol.openaiResponses,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.openai.com/v1',
    defaultModelId: 'gpt-4.1',
    sampleModels: ['gpt-4.1', 'gpt-5', 'o4-mini'],
    modelsDevProviderId: 'openai',
  ),
  ProviderPreset(
    id: 'anthropic',
    name: 'Anthropic Claude',
    description: 'Anthropic 官方 Messages 接口，支持扩展思考与工具调用。',
    protocol: ChatApiProtocol.anthropicMessages,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.anthropic.com',
    defaultModelId: 'claude-sonnet-4-5',
    sampleModels: ['claude-sonnet-4-5', 'claude-opus-4-1', 'claude-haiku-4-5'],
    modelsDevProviderId: 'anthropic',
  ),
  ProviderPreset(
    id: 'google',
    name: 'Google Gemini',
    description: 'Google Generative AI 官方接口，支持 Gemini 思考档位与预算。',
    protocol: ChatApiProtocol.googleGenerativeAi,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    defaultModelId: 'gemini-2.5-flash',
    sampleModels: ['gemini-2.5-flash', 'gemini-2.5-pro', 'gemini-3-pro-preview'],
    modelsDevProviderId: 'google',
  ),
  ProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    description: 'DeepSeek 官方接口，国内直连稳定，推荐新手首选。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.deepseek.com/v1',
    defaultModelId: 'deepseek-flash',
    sampleModels: ['deepseek-flash', 'deepseek-v4-pro'],
    defaultModelProfiles: _kDeepSeekDefaultModels,
    quickSetup: true,
    quickSetupOrder: 0,
    tutorialUrl: kDeepSeekTutorialUrl,
    tutorialLabel: '看 DeepSeek 教程（B 站）',
    consoleUrl: 'https://platform.deepseek.com/api_keys',
    modelsDevProviderId: 'deepseek',
  ),
  ProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    description: 'OpenRouter 聚合接口，可通过统一 Key 访问多家模型。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.aggregator,
    baseUrl: 'https://openrouter.ai/api/v1',
    sampleModels: ['openai/gpt-4.1', 'anthropic/claude-sonnet-4.5'],
    modelsDevProviderId: 'openrouter',
  ),
  ProviderPreset(
    id: 'siliconflow',
    name: '硅基流动 SiliconFlow',
    description: '硅基流动 OpenAI 兼容接口，提供多种开源与商用模型。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.aggregator,
    baseUrl: 'https://api.siliconflow.cn/v1',
    sampleModels: ['deepseek-ai/DeepSeek-V3', 'Qwen/Qwen2.5-72B-Instruct'],
    modelsDevProviderId: 'siliconflow-cn',
  ),
  ProviderPreset(
    id: 'moonshot',
    name: 'Kimi / Moonshot',
    description: '月之暗面 Kimi 官方接口，原生支持图片理解与多档思考。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.moonshot.cn/v1',
    defaultModelId: 'kimi-k3.2-flash',
    sampleModels: [
      'kimi-k3.2-flash',
      'kimi-k3.1-pro',
      'kimi-k3.1-pro-highspeed',
      'kimi-k3',
    ],
    defaultModelProfiles: _kMoonshotDefaultModels,
    quickSetup: true,
    quickSetupOrder: 1,
    consoleUrl: 'https://platform.moonshot.cn/console/api-keys',
    modelsDevProviderId: 'moonshotai-cn',
  ),
  ProviderPreset(
    id: 'zhipu',
    name: '智谱 GLM',
    description: '智谱开放平台官方接口，涵盖多模态与纯文本模型。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModelId: 'glm-5.4',
    sampleModels: ['glm-5.4', 'glm-5.3-flash', 'glm-5.3-flashx', 'glm-5.3'],
    defaultModelProfiles: _kZhipuDefaultModels,
    quickSetup: true,
    quickSetupOrder: 2,
    consoleUrl: 'https://bigmodel.cn/usercenter/proj-mgmt/apikeys',
    modelsDevProviderId: 'zhipuai',
  ),
  ProviderPreset(
    id: 'ollama',
    name: 'Ollama 本地模型',
    description: '本机 Ollama 服务的 OpenAI 兼容接口，无需云端 API Key。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.localCustom,
    baseUrl: 'http://127.0.0.1:11434/v1',
    requiresLanHttp: true,
    sampleModels: ['llama3.1', 'qwen2.5'],
  ),
  ProviderPreset(
    id: 'custom',
    name: '自定义供应商',
    description: '手动填写协议、服务地址、模型与鉴权方式。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.localCustom,
    baseUrl: '',
  ),
];

/// 快速配置弹窗中展示的精简官方平台（按 DeepSeek -> Kimi -> 智谱 排序）。
final List<ProviderPreset> kQuickSetupProviderPresets =
    List<ProviderPreset>.unmodifiable(
      (kChatProviderPresets.where((preset) => preset.quickSetup).toList()
        ..sort((a, b) => a.quickSetupOrder.compareTo(b.quickSetupOrder))),
    );

/// 按 ID 查找供应商预设。
ProviderPreset? chatProviderPresetById(String id) {
  final trimmed = id.trim();
  if (trimmed.isEmpty) return null;
  for (final preset in kChatProviderPresets) {
    if (preset.id == trimmed) return preset;
  }
  return null;
}

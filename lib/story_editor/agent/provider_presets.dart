import 'ai_settings.dart';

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
    this.requiresLanHttp = false,
    this.compat = const ChatApiCompat(),
  });

  final String id;
  final String name;
  final String description;
  final ChatApiProtocol protocol;
  final ProviderPresetGroup group;
  final String baseUrl;
  final String defaultModelId;
  final List<String> sampleModels;
  final bool requiresLanHttp;
  final ChatApiCompat compat;

  AiChatProviderProfile toProviderProfile({String? profileId}) =>
      AiChatProviderProfile(
        id: profileId ?? id,
        name: name,
        protocol: protocol,
        presetId: id,
        baseUrl: baseUrl,
        allowLanHttp: requiresLanHttp,
        activeModelId: defaultModelId,
        compat: compat,
      );
}

/// 内置供应商目录。顺序即设置页推荐顺序。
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
  ),
  ProviderPreset(
    id: 'deepseek',
    name: 'DeepSeek',
    description: 'DeepSeek 官方 OpenAI 兼容接口。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.deepseek.com/v1',
    defaultModelId: 'deepseek-chat',
    sampleModels: ['deepseek-chat', 'deepseek-reasoner'],
  ),
  ProviderPreset(
    id: 'openrouter',
    name: 'OpenRouter',
    description: 'OpenRouter 聚合接口，可通过统一 Key 访问多家模型。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.aggregator,
    baseUrl: 'https://openrouter.ai/api/v1',
    sampleModels: ['openai/gpt-4.1', 'anthropic/claude-sonnet-4.5'],
  ),
  ProviderPreset(
    id: 'siliconflow',
    name: '硅基流动 SiliconFlow',
    description: '硅基流动 OpenAI 兼容接口，提供多种开源与商用模型。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.aggregator,
    baseUrl: 'https://api.siliconflow.cn/v1',
    sampleModels: ['deepseek-ai/DeepSeek-V3', 'Qwen/Qwen2.5-72B-Instruct'],
  ),
  ProviderPreset(
    id: 'zhipu',
    name: '智谱 GLM',
    description: '智谱开放平台 OpenAI 兼容接口。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
    defaultModelId: 'glm-4.5',
    sampleModels: ['glm-4.5', 'glm-4-flash'],
  ),
  ProviderPreset(
    id: 'moonshot',
    name: 'Kimi / Moonshot',
    description: '月之暗面 Kimi 官方 OpenAI 兼容接口。',
    protocol: ChatApiProtocol.openaiCompletions,
    group: ProviderPresetGroup.official,
    baseUrl: 'https://api.moonshot.cn/v1',
    defaultModelId: 'moonshot-v1-8k',
    sampleModels: ['moonshot-v1-8k', 'kimi-k2-0905-preview'],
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

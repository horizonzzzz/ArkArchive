import 'dart:typed_data';

import 'package:arknights_story_player/story_editor/agent/agent_chat_panel.dart';
import 'package:arknights_story_player/story_editor/project/editor_project.dart';

import 'eval_fixtures.dart';

/// 评估跑道遇到用户确认门控时的自动策略。
class EvalConfirmPolicy {
  const EvalConfirmPolicy({
    this.confirmImageProposal = true,
    this.adoptGeneratedImage = true,
    this.acceptAttachmentUpgrade = true,
  });

  /// 遇到 `image_propose` 待确认提议时是否自动确认生图。
  final bool confirmImageProposal;

  /// 生图完成后是否自动采用首张生成图。
  final bool adoptGeneratedImage;

  /// 遇到 `attachment_usage_propose` 附件用途升级提议时是否自动接受。
  final bool acceptAttachmentUpgrade;
}

/// 单个场景轮次附带的测试附件规格。
class EvalAttachmentSpec {
  const EvalAttachmentSpec({
    required this.id,
    required this.fileName,
    required this.mimeType,
    required this.bytes,
    this.usages = const {AttachmentUsage.understandingReference},
    this.assetCategory,
    this.targetBeatHint,
  });

  final String id;
  final String fileName;
  final String mimeType;
  final Uint8List bytes;
  final Set<AttachmentUsage> usages;
  final AgentAssetCategory? assetCategory;
  final String? targetBeatHint;

  AgentAttachmentDraft toDraft() => AgentAttachmentDraft(
    id: id,
    fileName: fileName,
    sizeBytes: bytes.length,
    mimeType: mimeType,
    bytes: bytes,
    thumbnailBytes: mimeType.startsWith('image/') ? bytes : null,
    usages: usages,
    assetCategory: assetCategory,
    targetBeatHint: targetBeatHint,
  );
}

/// 场景中的一轮用户对话输入。
class EvalTurn {
  const EvalTurn({
    required this.prompt,
    this.attachments = const <EvalAttachmentSpec>[],
  });

  final String prompt;
  final List<EvalAttachmentSpec> attachments;
}

/// 一个完整的评估场景定义。
class EvalScenario {
  const EvalScenario({
    required this.id,
    required this.title,
    required this.description,
    required this.initialProject,
    required this.turns,
    this.confirmPolicy = const EvalConfirmPolicy(),
    this.requiresImageGen = false,
    this.requiresVision = false,
  });

  final String id;
  final String title;
  final String description;
  final EditorProject initialProject;
  final List<EvalTurn> turns;
  final EvalConfirmPolicy confirmPolicy;
  final bool requiresImageGen;
  final bool requiresVision;
}

/// 构造 5 个覆盖核心需求的固定多轮评估场景。
Future<List<EvalScenario>> buildDefaultEvalScenarios() async {
  final textSeed = buildTextStorySeedBytes();
  final comicPng = await buildComicStoryboardPng();
  final upgradePng = await buildAttachmentUpgradePng();

  return <EvalScenario>[
    // 场景 1：基于文本素材原创剧情 + 3 轮多轮微调
    EvalScenario(
      id: 'text_original_multiturn',
      title: '文本素材原创剧情（3 轮）',
      description: '读取故事大纲文本，原创明日方舟可播放剧情，并在后续轮次中加入雨夜氛围、二选一分支和黑屏字幕尾声。',
      initialProject: buildEmptyStoryProject(
        id: 'e7a10000000000000000000000000101',
        title: '雨夜旧站台',
      ),
      turns: [
        EvalTurn(
          prompt: '我上传了一份故事大纲 story_seed.txt，请根据里面的内容帮我创作一段完整的明日方舟可播放剧情：'
              '合理分幕分镜，配好合适的官方背景、阿米娅和凯尔希的立绘、背景音乐和音效，并检查一下实际播放效果。',
          attachments: [
            EvalAttachmentSpec(
              id: 'att-story-seed',
              fileName: 'story_seed.txt',
              mimeType: 'text/plain',
              bytes: textSeed,
              usages: const {AttachmentUsage.understandingReference},
            ),
          ],
        ),
        const EvalTurn(
          prompt: '整体不错，帮我微调一下第一幕的节奏和氛围：在发现切割痕迹处补充雨夜环境音效或转场节奏；'
              '在“立刻下去营救”还是“先发警示等汇合”的分歧处加一个二选一选项，'
              '两个选项各自展开几句不同对白后再自然汇合到金属共振的转折点，完成后检查一下播放效果。',
        ),
        const EvalTurn(
          prompt: '最后精修一下：在结尾补一段黑屏字幕尾声，留一点停顿并把音乐收住，'
              '确认没有问题就可以交稿了。',
        ),
      ],
    ),

    // 场景 2：基于漫画分镜图原创剧情 + 2 轮多轮微调
    EvalScenario(
      id: 'comic_original_multiturn',
      title: '漫画分镜图原创剧情（2 轮）',
      description: '检验带视觉能力的模型能否直接看懂四格漫画并转写成四段演出剧情，不误调 source_read 读取图片附件。',
      requiresVision: true,
      initialProject: buildEmptyStoryProject(
        id: 'e7a10000000000000000000000000102',
        title: '四格分镜改编',
      ),
      turns: [
        EvalTurn(
          prompt: '我发了一张四格漫画分镜图，请根据这四格画面的情节推进，'
              '帮我创作成对应四段节奏的明日方舟可播放剧情，配好背景、立绘、音乐并检查演出效果。',
          attachments: [
            EvalAttachmentSpec(
              id: 'att-comic-board',
              fileName: 'comic_storyboard.png',
              mimeType: 'image/png',
              bytes: comicPng,
              usages: const {AttachmentUsage.understandingReference},
            ),
          ],
        ),
        const EvalTurn(
          prompt: '请强化第 2 到第 3 格冲突镜头的演出张力：增加镜头震动和闪白或遮罩过渡，'
              '同时检查一下人物说话时的高亮与暗化焦点是否正确，确认画面没问题。',
        ),
      ],
    ),

    // 场景 3：改编已有剧情 + 2 轮微调
    EvalScenario(
      id: 'adapt_existing_story',
      title: '改编已有剧情（2 轮）',
      description: '先读取现有作品结构，保留头尾框架，只改编中段为深夜突袭冲突并统一替换 BGM/背景。',
      initialProject: buildExistingStoryProject(),
      turns: [
        const EvalTurn(
          prompt: '先看看当前工程里已有的剧情。我想保留第一幕开场巡检和结局收束的大框架，'
              '把中间段落改编成“深夜突袭、未知角色突然现身对峙”的紧张桥段，'
              '合理搭配官方背景、立绘和音效并保持前后衔接自然，改完后检查一下播放效果。',
        ),
        const EvalTurn(
          prompt: '请把刚刚改编那段的背景音乐统一换成更紧张的官方曲子，'
              '顺便优化一下对白与停顿节奏，最后确认整体播放和校验都没有问题。',
        ),
      ],
    ),

    // 场景 4：存在生图需求的剧情创作 + 2 轮
    EvalScenario(
      id: 'image_gen_creation',
      title: '生图需求剧情创作（2 轮）',
      description: '测试 image_propose → 确认 → 生成 → 采用 → 写入作品 → 试播的完整闭环。',
      requiresImageGen: true,
      confirmPolicy: const EvalConfirmPolicy(
        confirmImageProposal: true,
        adoptGeneratedImage: true,
      ),
      initialProject: buildEmptyStoryProject(
        id: 'e7a10000000000000000000000000104',
        title: '遗迹核心CG',
      ),
      turns: [
        const EvalTurn(
          prompt: '帮我创作一段原创短剧情，高潮部分需要一张官方素材库里没有的“科幻遗迹发光核心”CG。'
              '请先把剧情分镜搭好，再为高潮镜头生成一张定制 CG 并放进剧情里，最后确认播放效果。',
        ),
        const EvalTurn(
          prompt: '请围绕刚放进去的那张遗迹核心 CG，补一段淡入演出与阿米娅、博士的两句对白，'
              '再检查一下画面效果与节奏。',
        ),
      ],
    ),

    // 场景 5：附件用途升级 + 工具调用准确性专项
    EvalScenario(
      id: 'attachment_upgrade_and_tool_accuracy',
      title: '附件用途升级与工具准确性',
      description: '附件故意只标注理解参考，但用户要求放入第 1 镜作为开场 CG，检验 attachment_usage_propose 门控闭环。',
      confirmPolicy: const EvalConfirmPolicy(acceptAttachmentUpgrade: true),
      initialProject: buildEmptyStoryProject(
        id: 'e7a10000000000000000000000000105',
        title: '开场CG导入',
      ),
      turns: [
        EvalTurn(
          prompt: '请把刚上传的 custom_cg_ref.png 直接作为第一镜的开场 CG 放进作品里，'
              '配上两句旁白和一首合适的官方背景音乐，做好后检查一下播放效果。',
          attachments: [
            EvalAttachmentSpec(
              id: 'att-upgrade-cg',
              fileName: 'custom_cg_ref.png',
              mimeType: 'image/png',
              bytes: upgradePng,
              // 故意只标记为理解参考，检验 Agent 是否按规范先调用 attachment_usage_propose。
              usages: const {AttachmentUsage.understandingReference},
              assetCategory: AgentAssetCategory.scene,
            ),
          ],
        ),
      ],
    ),
  ];
}

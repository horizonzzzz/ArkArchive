/// `asset_import` 工具对外暴露的输入模式。
enum StoryAssetImportMode {
  /// 内置 Agent 模式：只允许导入已登记并授权的附件引用（`attachmentRef`）。
  attachmentRef,

  /// 外部 MCP 模式：只允许导入位于用户授权本地导入目录内的文件路径（`filePath`）。
  filePath,
}

/// 跨内置 Agent 与外部 MCP 复用的工具定义，不依赖具体对话协议模型层。
class StoryEditorToolSpec {
  const StoryEditorToolSpec({
    required this.name,
    required this.description,
    this.inputSchema = const <String, Object?>{'type': 'object'},
  });

  final String name;
  final String description;
  final Map<String, Object?> inputSchema;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };
}

/// 剧情编辑器共享工具注册表，统一维护工具 Schema、`story_patch` 规则与纠错示例。
abstract final class StoryEditorToolRegistry {
  /// 构建共享工具清单。
  ///
  /// 不包含内置对话面板专属的 `attachment_usage_propose` 与 `image_propose`。
  /// 当 [includeEvidenceImage] 为 true 时，在 `evidence_read` 中暴露 `includeImage` 参数。
  static List<StoryEditorToolSpec> buildSharedToolSpecs({
    required bool canWrite,
    required bool hasLore,
    bool includeSourceRead = true,
    StoryAssetImportMode assetImportMode = StoryAssetImportMode.attachmentRef,
    bool includeEvidenceImage = false,
  }) {
    final specs = <StoryEditorToolSpec>[
      if (includeSourceRead)
        _spec(
          'source_read',
          '读取文本附件或原稿正文。图片附件已直接随对话消息提供，无需对图片附件调用此工具（图片和音频仅返回元数据）。',
          properties: const {
            'attachmentRef': {'type': 'string', 'description': '附件引用 ID'},
            'ref': {'type': 'string', 'description': '同 attachmentRef'},
          },
        ),
      _spec(
        'story_read',
        '按视图读取当前作品结构、详情、源码或差异。view 可选：outline 看大纲；detail 配合 ref（如 s1 / b2 / c1）看详情；source 看编译源码与行号映射；diff 看版本差异（compareRevision 可省略，默认与版本 0 对比）。',
        properties: const {
          'view': {
            'type': 'string',
            'enum': ['outline', 'detail', 'source', 'diff'],
            'description': '读取视图，默认 outline',
          },
          'ref': {
            'type': 'string',
            'description': 'detail 目标引用（如 s1、b2、c1），其他视图可省略',
          },
          'cursor': {'type': 'integer', 'description': '分页游标'},
          'limit': {'type': 'integer', 'description': '返回条数上限'},
          'compareRevision': {
            'type': 'integer',
            'description': 'diff 对比版本号，省略时默认与版本 0 对比',
          },
        },
      ),
      _spec(
        'command_catalog',
        '查询受支持指令目录、参数键名与示例。常用指令：dialogue(args: name, text)、delay(args: time)、background(args: image)、charslot(args: slot, name, focus)。无过滤或按 category / keyword 检索时返回紧凑索引；传 commands（推荐批量）或 command 获取精确指令的完整参数语义与示例。',
        properties: const {
          'keyword': {'type': 'string', 'description': '关键词模糊检索'},
          'category': {'type': 'string', 'description': '分类过滤'},
          'command': {'type': 'string', 'description': '精确指令 tag 名'},
          'commands': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '批量精确指令 tag 名列表，一次查齐多条指令完整定义',
          },
        },
      ),
      _spec(
        'asset_search',
        '搜索作品素材、可用于作品的附件和官方目录（默认包含官方目录，online 为应用可在线加载的素材键）；返回受控 category、summary、tags、scriptCount 与分类分布 categories',
        properties: const {
          'keyword': {'type': 'string', 'description': '关键词'},
          'type': {
            'type': 'string',
            'description':
                '类型过滤，支持 background / character / cg / music / sound / image / audio',
          },
          'category': {
            'type': 'string',
            'description': '受控分类筛选（如「室内·建筑」「人物特写」）；可先查看返回中的 categories 分布再筛选',
          },
          'includeMaterials': {
            'type': 'boolean',
            'description': '是否搜索官方素材目录，默认 true',
          },
          'limit': {'type': 'integer', 'description': '返回条数上限，默认 20，上限 50'},
          'cursor': {'type': 'integer', 'description': '分页起始位置'},
        },
      ),
      _spec(
        'asset_preview',
        '查看单个或最多 9 个素材详情；人物立绘同时返回可用形象、差分键与中文表情标签。视觉模式下会把候选背景、CG 或立绘拼成 1 张带 [1]..[N] 编号的 Contact Sheet 对照图（单图则返回轻量缩略图）；同一轮已预览过的素材默认跳过重复拉图',
        properties: const {
          'assetKey': {'type': 'string', 'description': '素材键'},
          'assetKeys': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '批量素材键列表，去重后最多一次预览 9 个；多图自动拼为 1 张带 [1]..[N] 编号的对照拼图',
          },
          'force': {
            'type': 'boolean',
            'description': '默认 false；仅当确需重新拉取本轮已看过的素材图时传 true',
          },
          'keyword': {'type': 'string', 'description': '素材名称关键词'},
          'includeMaterials': {
            'type': 'boolean',
            'description': '是否搜索官方素材目录，默认 true',
          },
        },
      ),
      _spec('story_validate', '运行作品静态结构与资源引用校验'),
      _spec(
        'story_preview',
        '对当前作品运行离屏试播并返回轨迹、检查项与画面摘要；可用 route 指定分支选项补跑未覆盖分支',
        properties: const {
          'route': {
            'type': 'object',
            'additionalProperties': {'type': 'string'},
            'description': '可选分支路线，键为 decision 指令引用（如 c15），值为要选择的选项 value（如 "2"）',
          },
        },
      ),
      _spec(
        'evidence_read',
        '读取试播报告的时间区间、帧或指令证据',
        properties: {
          'reportId': const {'type': 'string', 'description': '试播报告 ID（可省略，默认最新）'},
          'fromMs': const {'type': 'number', 'description': '起始毫秒'},
          'toMs': const {'type': 'number', 'description': '结束毫秒'},
          'frameId': const {'type': 'string', 'description': '帧 ID，如 f001'},
          'commandRef': const {'type': 'string', 'description': '指令引用，如 c0'},
          'beatRef': const {'type': 'string', 'description': '分镜稳定引用，如 b2'},
          if (includeEvidenceImage)
            'includeImage': const {
              'type': 'boolean',
              'description': '当传入 frameId 且调用方允许返图时，是否同时返回对应关键帧图像',
            },
        },
      ),
    ];

    if (hasLore) {
      specs.addAll([
        _spec(
          'lore_search',
          '检索明日方舟原作剧情、人物档案、模组故事、干员语音、时装文案、集成战略档案，以及塞壬唱片（music）与《泰拉记事社》官方漫画（comic）（只读）。用于查证原作剧情、人物设定、台词口吻、歌曲或官方漫画编目；不读取当前作品（用 story_read），也不查素材键（用 asset_search）。query 与 chapter/groupType/speaker/personId/formId/sourceTypes 至少填一项。注意：chapter/groupType/speaker/lineTypes 仅适用于 AVG 剧情（story），scope="dialogue" 或传入剧情专属过滤时默认不混入扩展档案；music 与 comic 仅做目录元数据检索（歌词与漫画正文需通过 lore_read 展开），且冷启动默认全局检索会跳过未预热的远程目录（需查音乐/漫画请显式传 sourceTypes=["music"] 或 ["comic"]）；若只需浏览集成战略、塞壬唱片或官方漫画完整目录，直接调用 lore_read(target=...) 并省略具体 ID。返回结果包含 totalHits、searchedSources/skippedSources，extraHits 已附带可直接传给 lore_read 的 readArgs。',
          properties: const {
            'scope': {
              'type': 'string',
              'enum': ['all', 'dialogue', 'story', 'character'],
              'description':
                  '检索范围，默认 all；dialogue 仅查剧情对白（除非显式传 sourceTypes）',
            },
            'sourceTypes': {
              'type': 'array',
              'items': {
                'type': 'string',
                'enum': [
                  'story',
                  'module',
                  'voice',
                  'skin',
                  'roguelike',
                  'music',
                  'comic',
                ],
              },
              'description':
                  '可选来源过滤：story（AVG剧情）/ module（干员模组）/ voice（干员语音）/ skin（时装文案）/ roguelike（集成战略）/ music（塞壬唱片专辑与曲目元数据）/ comic（泰拉记事社官方漫画编目）',
            },
            'query': {'type': 'string', 'description': '关键词（支持异格/形态名检索扩展档案）'},
            'chapter': {'type': 'string', 'description': '章节过滤（仅适用于 story）'},
            'groupType': {'type': 'string', 'description': '剧情分组类型过滤（仅适用于 story）'},
            'speaker': {'type': 'string', 'description': '说话人过滤（仅适用于 story）'},
            'personId': {'type': 'string', 'description': '人物 ID 过滤'},
            'formId': {
              'type': 'string',
              'description':
                  '可选干员形态/异格 ID 过滤：仅适用于 module / voice / skin（省略 sourceTypes 时自动限定这三类）或 scope="character"；不可与 scope="dialogue"/"story"、剧情过滤或 story/roguelike/music/comic 同用',
            },
            'lineTypes': {
              'type': 'array',
              'items': {'type': 'string'},
              'description': '台词/行类型过滤列表（仅适用于 story）',
            },
            'sort': {
              'type': 'string',
              'enum': ['relevance', 'storyOrder'],
              'description': '排序方式，默认 relevance',
            },
            'limit': {'type': 'integer', 'description': '返回条数上限，默认 8，上限 20'},
            'maxHitsPerStory': {
              'type': 'integer',
              'description': '每篇剧情最多命中数，默认 3，上限 5',
            },
          },
        ),
        _spec(
          'lore_read',
          '只读查询原作资料。优先直接使用 lore_search 返回的 readArgs；手动调用时仅传当前 target 适用的字段，未用到的可选参数请直接省略（不要填空字符串或默认值），混传其他 target 的非空参数会返回 INVALID_OPERATION 并附带合法字段表。'
          '各 target 允许字段：'
          'story（storyPath 必填，可选 view/anchorLineIndex/anchorCommandIndex/startIndex/startCommandIndex/before/after/limit）；'
          'character（personId 必填，可选 section/formId/entryId/cursor/limit）；'
          'roguelike（可选 topicId/section/entryId/cursor/limit，省略 topicId 返回主题清单）；'
          'music（可选 albumCid/songCid/cursor/limit，均省略返回专辑清单）；'
          'comic（可选 comicCid/episodeCid/startPage/pageCount/pageNumbers/detailMode/includeImages/cursor/limit，均省略返回漫画清单）。'
          '人物条目重名时根据 AMBIGUOUS_ENTRY 提示补充 formId。列表按 nextCursor 继续，遇到 RESULT_TOO_LARGE 时减小 limit 或指定分区。',
          required: const ['target'],
          properties: const {
            'target': {
              'type': 'string',
              'enum': ['story', 'character', 'roguelike', 'music', 'comic'],
              'description': '读取目标：story、character、roguelike、music 或 comic',
            },
            'storyPath': {
              'type': 'string',
              'description': 'target=story 时的剧情路径',
            },
            'view': {
              'type': 'string',
              'enum': ['text', 'raw'],
              'description': '剧情读取视图，默认 text',
            },
            'anchorCommandIndex': {
              'type': 'integer',
              'description': 'raw 视图锚点指令序号',
            },
            'anchorLineIndex': {
              'type': 'integer',
              'description': 'text 视图锚点行号',
            },
            'before': {
              'type': 'integer',
              'description': 'raw 视图前文行数，默认 20，上限 60',
            },
            'after': {
              'type': 'integer',
              'description': 'raw 视图后文行数，默认 40，上限 80',
            },
            'startIndex': {
              'type': 'integer',
              'description': 'text 视图起始行，默认 0',
            },
            'startCommandIndex': {
              'type': 'integer',
              'description': 'raw 视图起始指令序号，默认 0',
            },
            'limit': {
              'type': 'integer',
              'description':
                  '返回上限：text 默认 40、上限 100；raw 默认 60、上限 120；character/roguelike/music/comic 默认 20、上限 50',
            },
            'personId': {
              'type': 'string',
              'description': 'target=character 时的人物 ID',
            },
            'formId': {
              'type': 'string',
              'description':
                  'target=character 时可选形态 ID 过滤（须归属于该 personId，否则返回 FORM_MISMATCH；不可与 section="appearances" 同用）',
            },
            'topicId': {
              'type': 'string',
              'description': 'target=roguelike 时的主题 ID（如 rogue_1）；省略返回主题清单（此时不可传非 summary 的 section 或 entryId）',
            },
            'entryId': {
              'type': 'string',
              'description':
                  '可选条目 ID 精准读取：target=roguelike 时须配合 topicId（可省略 section 自动跨收藏品/小队/结局定位）；target=character 时仅支持配合 section="modules"/"voices"/"skins" 按模组 ID、语音 ID（如 CN_044）或时装 skinId 精准读取单条（跨形态重名返 AMBIGUOUS_ENTRY，未命中返 RESOURCE_NOT_FOUND）',
            },
            'albumCid': {
              'type': 'string',
              'description': 'target=music 时的塞壬唱片专辑 CID；与 songCid 均省略时返回专辑清单',
            },
            'songCid': {
              'type': 'string',
              'description': 'target=music 时的塞壬唱片单曲 CID；传入时读取单曲信息与官方 LRC 同步歌词',
            },
            'comicCid': {
              'type': 'string',
              'description': 'target=comic 时的泰拉记事社漫画 CID；省略返回漫画清单',
            },
            'episodeCid': {
              'type': 'string',
              'description': 'target=comic 时的话数 CID（须同时提供 comicCid）；省略返回简介与话数目录，传入时读取本话页面',
            },
            'startPage': {
              'type': 'integer',
              'description': 'target=comic 且传入 episodeCid 时的起始 1 基页码，默认 1',
            },
            'pageCount': {
              'type': 'integer',
              'description': 'target=comic 且 detailMode=sheet 时本次拼图读取页数，默认 4，上限 6',
            },
            'pageNumbers': {
              'type': 'array',
              'items': {'type': 'integer'},
              'description': 'target=comic 且传入 episodeCid 时可选精确 1 基页码列表（最多 6 页，优先于 startPage/pageCount）',
            },
            'includeImages': {
              'type': 'boolean',
              'description':
                  'target=comic 且传入 episodeCid 时是否返回漫画图像拼图（仅支持图片多模态的模型生效，默认 true）',
            },
            'detailMode': {
              'type': 'string',
              'enum': ['sheet', 'single'],
              'description':
                  'target=comic 且传入 episodeCid 时的看页清晰度模式：sheet（默认，多页拼成 1 张带 P1..PN 角标对照图，省 token 高效速览）；single（单页高清图，用于细读小字对白）',
            },
            'section': {
              'type': 'string',
              'enum': [
                'all',
                'profile',
                'appearances',
                'modules',
                'voices',
                'skins',
                'summary',
                'relics',
                'squads',
                'endings',
              ],
              'description':
                  '读取分区：character 支持 all/profile/appearances/modules/voices/skins；roguelike 支持 summary/relics/squads/endings',
            },
            'cursor': {'type': 'integer', 'description': '列表分页使用上次返回的 nextCursor，默认 0。按 entryId 读取单条时省略。'},
          },
        ),
      ]);
    }

    if (canWrite) {
      specs.add(switch (assetImportMode) {
        StoryAssetImportMode.attachmentRef => _spec(
          'asset_import',
          '把已授权且标注为作品素材的附件导入当前作品素材库',
          required: const ['attachmentRef'],
          properties: const {
            'attachmentRef': {'type': 'string', 'description': '已登记的附件 ID'},
          },
        ),
        StoryAssetImportMode.filePath => _spec(
          'asset_import',
          '把本地图片或音频文件导入当前作品素材库，文件路径须位于用户授权的本地导入目录内（拦截路径穿越）',
          required: const ['filePath'],
          properties: const {
            'filePath': {
              'type': 'string',
              'description': '待导入文件绝对路径，必须位于用户授权的本地导入目录内',
            },
            'name': {
              'type': 'string',
              'description': '可选，导入后的素材名称；缺省取原文件名',
            },
          },
        ),
      });
      specs.add(_buildStoryPatchSpec());
    }

    return specs;
  }

  static StoryEditorToolSpec _buildStoryPatchSpec() => _spec(
    'story_patch',
    '提交结构化编辑批次，自动落盘、静态校验并触发离屏试播。'
        'operations 数组每项必须带 op 字段：'
        'set_metadata / insert_scene / insert_beat / insert_commands / update_args / '
        'replace_command / replace_raw / move / duplicate / remove / set_marker / '
        'import_script / insert_dialogues / attach_asset / replace_asset / rename_asset / rename。'
        'move、duplicate、remove、set_marker、rename 统一用 ref 指定目标；移动或复制可用 parent（幕或分镜父级）与 before/after/index 定位。'
        'rename 使用 ref（幕 s* 或分镜 b* 引用）与 title 重命名幕或分镜；update_args 仅用于指令引用 c*。'
        '同批次中 insert_beat 定义的 tempRef 可立即被后续 insert_commands 的 beatRef 引用。'
        'attach_asset 通过 assetRef 引用已导入/暂存素材键（或改用 base64 提供字节），name 缺少扩展名时会自动按真实格式补齐；不要使用 asset_import 导入 local_* 键。'
        'insert_commands 的 commands 推荐传 {tag, args} 结构化对象；字符串条目仅当能解析为已知可执行指令且无未知参数/空值时允许，否则直接报错拒绝；确需原样保存文本时必须显式传 {raw: "..."}。'
        'insert_commands 提供 after/before 指令锚点时可省略 beatRef。',
    required: const ['operations', 'baseRevision'],
    properties: {
      'baseRevision': {
        'type': 'integer',
        'description': '当前作品版本号（乐观锁，从 story_read 获取）',
      },
      'requestId': {'type': 'string', 'description': '幂等请求 ID'},
      'dryRun': {'type': 'boolean', 'description': '仅预演不落盘，默认 false'},
      'operations': {
        'type': 'array',
        'description': '结构化编辑操作列表',
        'items': {
          'type': 'object',
          'properties': {
            'op': {
              'type': 'string',
              'enum': [
                'set_metadata',
                'insert_scene',
                'insert_beat',
                'insert_commands',
                'update_args',
                'replace_command',
                'replace_raw',
                'move',
                'duplicate',
                'remove',
                'set_marker',
                'import_script',
                'insert_dialogues',
                'attach_asset',
                'replace_asset',
                'rename_asset',
                'rename',
              ],
            },
            'ref': {
              'type': 'string',
              'description':
                  '目标引用；move/duplicate/remove/set_marker/rename 必填，update_args/replace_command/replace_raw 可替代 commandRef',
            },
            'sceneRef': {'type': 'string'},
            'beatRef': {'type': 'string'},
            'commandRef': {'type': 'string'},
            'parent': {
              'type': 'string',
              'description': 'move/duplicate 的父级引用（幕或分镜）',
            },
            'before': {'type': 'string', 'description': '插入/移动/复制到该引用之前'},
            'after': {'type': 'string', 'description': '插入/移动/复制到该引用之后'},
            'index': {
              'type': 'integer',
              'description': '插入/移动/复制的数字位置（从 0 开始）',
            },
            'tempRef': {'type': 'string'},
            'tempRefs': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'refKey': {'type': 'string'},
            'beatTempRef': {'type': 'string'},
            'title': {
              'type': 'string',
              'description':
                  '标题：用于 set_metadata（放在顶层字段，当前作品模型不支持 description）、insert_scene、insert_beat、rename',
            },
            'beatTitle': {
              'type': 'string',
              'description': '仅用于 insert_scene 指定初始分镜标题',
            },
            'name': {
              'type': 'string',
              'description': '指令名、素材名或 rename_asset 的新名称',
            },
            'tag': {'type': 'string'},
            'commands': {
              'type': 'array',
              'description':
                  'insert_commands 指令列表；推荐传 {tag, args} 结构化对象；字符串条目仅当能解析为已知可执行指令且无未知参数/空值时允许，否则报错拒绝；确需原样保存文本时必须显式传 {raw: "..."}。',
              'items': {
                'anyOf': [
                  {'type': 'string'},
                  {
                    'type': 'object',
                    'properties': {
                      'tag': {'type': 'string'},
                      'name': {'type': 'string'},
                      'args': {'type': 'object'},
                      'raw': {'type': 'string'},
                    },
                    'additionalProperties': true,
                  },
                ],
              },
            },
            'args': {'type': 'object'},
            'unset': {
              'type': 'array',
              'items': {'type': 'string'},
            },
            'raw': {'type': 'string'},
            'marker': {
              'type': 'object',
              'properties': {
                'color': {
                  'type': 'string',
                  'enum': ['amber', 'red', 'cyan', 'green', 'purple'],
                  'description': '仅支持这 5 个预设色名，不支持十六进制色值',
                },
                'note': {'type': 'string'},
              },
              'additionalProperties': true,
            },
            'color': {
              'type': 'string',
              'enum': ['amber', 'red', 'cyan', 'green', 'purple'],
              'description': '仅支持这 5 个预设色名，不支持十六进制色值',
            },
            'note': {'type': 'string'},
            'script': {'type': 'string'},
            'splitMode': {
              'type': 'string',
              'enum': ['sentence', 'paragraph'],
            },
            'split': {
              'type': 'string',
              'enum': ['sentence', 'paragraph'],
            },
            'lines': {
              'anyOf': [
                {'type': 'string'},
                {
                  'type': 'array',
                  'items': {
                    'anyOf': [
                      {'type': 'string'},
                      {
                        'type': 'object',
                        'properties': {
                          'speaker': {'type': 'string'},
                          'text': {'type': 'string'},
                        },
                        'required': ['text'],
                        'additionalProperties': true,
                      },
                    ],
                  },
                },
              ],
            },
            'text': {'type': 'string'},
            'speaker': {'type': 'string'},
            'mode': {
              'type': 'string',
              'enum': ['commands', 'beats'],
            },
            'key': {'type': 'string'},
            'oldKey': {'type': 'string'},
            'assetRef': {
              'type': 'string',
              'description':
                  'attach_asset 引用的已导入/暂存素材键（与 base64 二选一）；name 缺少扩展名时自动按真实格式补齐',
            },
            'newKey': {'type': 'string'},
            'newAssetRef': {'type': 'string'},
            'base64': {'type': 'string'},
            'data': {'type': 'string'},
            'type': {'type': 'string'},
            'modifySource': {'type': 'boolean'},
            'scopeRef': {'type': 'string'},
          },
          'required': ['op'],
          'additionalProperties': false,
          'allOf': patchOperationRules(),
        },
      },
    },
  );

  /// 构造 `story_patch` 单条操作的 JSON Schema 条件约束列表。
  static List<Map<String, Object?>> patchOperationRules() {
    const position = ['before', 'after', 'index'];
    const temp = ['tempRef', 'refKey'];
    const target = ['ref', 'commandRef'];
    return [
      _patchRule(
        'set_metadata',
        ['title', 'args'],
        oneOfFields: ['title', 'args'],
      ),
      _patchRule('insert_scene', [
        'title',
        'beatTitle',
        'beatTempRef',
        ...position,
        ...temp,
      ]),
      _patchRule(
        'insert_beat',
        ['sceneRef', 'title', 'beatTitle', ...position, ...temp],
        required: ['sceneRef'],
      ),
      _patchRule(
        'insert_commands',
        ['beatRef', 'commands', 'tempRef', 'tempRefs', ...position],
        required: ['commands'],
        oneOfFields: ['beatRef', 'before', 'after'],
      ),
      _patchRule('update_args', [
        ...target,
        'args',
        'unset',
      ], oneOfFields: target),
      _patchRule(
        'replace_command',
        [...target, 'name', 'tag', 'args'],
        oneOfFields: target,
        anotherGroup: ['name', 'tag'],
      ),
      _patchRule(
        'replace_raw',
        [...target, 'raw'],
        required: ['raw'],
        oneOfFields: target,
      ),
      for (final op in ['move', 'duplicate'])
        _patchRule(
          op,
          ['ref', 'parent', 'sceneRef', 'beatRef', ...position, ...temp],
          required: ['ref'],
        ),
      _patchRule('remove', ['ref'], required: ['ref']),
      _patchRule(
        'set_marker',
        ['ref', 'marker', 'color', 'note'],
        required: ['ref'],
      ),
      _patchRule(
        'import_script',
        ['script', 'title', 'splitMode', 'split', 'tempRef', 'tempRefs'],
        required: ['script'],
      ),
      _patchRule(
        'insert_dialogues',
        ['beatRef', 'lines', 'text', 'speaker', 'mode', ...position],
        required: ['beatRef'],
        oneOfFields: ['lines', 'text'],
      ),
      _patchRule(
        'attach_asset',
        ['name', 'key', 'assetRef', 'base64', 'data'],
        required: ['name'],
        oneOfFields: ['key', 'assetRef', 'base64', 'data'],
      ),
      _patchRule(
        'replace_asset',
        [
          'key',
          'oldKey',
          'newKey',
          'newAssetRef',
          'assetRef',
          'base64',
          'data',
          'name',
          'type',
          'modifySource',
          'scopeRef',
          'sceneRef',
          'beatRef',
        ],
        oneOfFields: ['key', 'oldKey'],
        anotherGroup: ['newKey', 'newAssetRef', 'assetRef', 'base64', 'data'],
      ),
      _patchRule('rename_asset', ['key', 'name'], required: ['key', 'name']),
      _patchRule(
        'rename',
        ['ref', 'sceneRef', 'beatRef', 'title'],
        required: ['title'],
        oneOfFields: ['ref', 'sceneRef', 'beatRef'],
      ),
    ];
  }

  /// 返回指定 `story_patch` 操作类型的最小有效示例，用于参数错误时辅助修正。
  static Map<String, Object?>? patchExample(Object? op) => switch (op) {
    'set_metadata' => {'op': op, 'title': '作品名'},
    'insert_commands' => {
      'op': op,
      'beatRef': 'b2',
      'commands': [
        {
          'tag': 'dialogue',
          'args': {'text': '台词'},
        },
      ],
    },
    'insert_beat' => {'op': op, 'sceneRef': 's1', 'title': '分镜名'},
    'insert_scene' => {'op': op, 'title': '幕名'},
    'update_args' => {
      'op': op,
      'commandRef': 'c3',
      'args': {'text': '新台词'},
    },
    'replace_command' => {
      'op': op,
      'commandRef': 'c3',
      'tag': 'dialogue',
      'args': {'text': '新台词'},
    },
    'replace_raw' => {'op': op, 'commandRef': 'c3', 'raw': '[Dialog]'},
    'move' || 'duplicate' => {'op': op, 'ref': 'c3', 'after': 'c4'},
    'remove' => {'op': op, 'ref': 'c3'},
    'set_marker' => {'op': op, 'ref': 'b2', 'color': 'cyan'},
    'import_script' => {'op': op, 'script': '[name="旁白"] 远处亮起了灯。'},
    'insert_dialogues' => {
      'op': op,
      'beatRef': 'b2',
      'lines': ['一行台词'],
    },
    'attach_asset' => {'op': op, 'name': '背景.png', 'assetRef': 'local_素材键'},
    'replace_asset' => {
      'op': op,
      'oldKey': 'local_原素材键',
      'newAssetRef': 'local_新素材键',
    },
    'rename_asset' => {'op': op, 'key': 'local_素材键', 'name': '新的素材名.png'},
    'rename' => {'op': op, 'ref': 'b2', 'title': '分镜名'},
    _ => null,
  };

  static Map<String, Object?> _patchRule(
    String op,
    List<String> fields, {
    List<String> required = const [],
    List<String> oneOfFields = const [],
    List<String> anotherGroup = const [],
  }) => {
    'if': {
      'properties': {
        'op': {'const': op},
      },
    },
    'then': {
      'properties': {'op': true, for (final field in fields) field: true},
      'additionalProperties': false,
      if (required.isNotEmpty) 'required': required,
      if (oneOfFields.isNotEmpty || anotherGroup.isNotEmpty)
        'allOf': [
          for (final alternatives in [oneOfFields, anotherGroup])
            if (alternatives.isNotEmpty)
              {
                'anyOf': [
                  for (final field in alternatives)
                    {
                      'required': [field],
                    },
                ],
              },
        ],
    },
  };

  static StoryEditorToolSpec _spec(
    String name,
    String description, {
    Map<String, Object?> properties = const {},
    List<String> required = const [],
  }) => StoryEditorToolSpec(
    name: name,
    description: description,
    inputSchema: <String, Object?>{
      'type': 'object',
      if (properties.isNotEmpty) 'properties': properties,
      if (required.isNotEmpty) 'required': required,
      'additionalProperties': true,
    },
  );
}

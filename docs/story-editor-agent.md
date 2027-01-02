# 剧情编辑器 AI 助手与桌面 MCP

本文维护「方舟档案室」剧情编辑器内置对话 Agent 与桌面端本机 Streamable HTTP MCP 的架构、模块职责、工具与安全契约、离屏试播标准以及当前已知限制。手动编辑、试播和打开已保存作品不依赖任何模型服务或 MCP；内置剧情助手与桌面 MCP 均默认关闭、可独立启用。

编辑器整体工作区与素材约定见 [剧情编辑器](story-editor.md)，偏好与密钥存储见 [设置、应用更新与发行](settings-and-updates.md)，目录整理基线见 [代码目录与测试导航](code-structure.md)，测试规范见 [测试编写规范](testing.md)。

| 入口 | 目标平台 | 用户配置项 | 职责边界 |
| --- | --- | --- | --- |
| 内置剧情助手 | Windows、macOS、Linux、Android | 对话模型供应商与 API Key；需要生图时独立配置生图服务地址与 API Key | 管理对话循环、实时直改当前作品、后台多作品会话池、离屏试播与统一撤销栈；生图与附件用途升级须经应用内二次确认 |
| 桌面外部 Agent（MCP） | Windows、macOS、Linux | 桌面端启用本机 Streamable HTTP 服务（`127.0.0.1:<port>/mcp`，无 Bearer Token），按作品开启授权（授权后允许读取，写入需由外部客户端调用 `story_edit_session(action="begin")` 开启编辑回合，5 分钟空闲自动释放）并可选配置导入目录白名单 | 与内置助手共用 `lib/story_editor/tools/` 单一工具注册表与执行器，共享编辑器工作区与统一撤销栈；不暴露 `image_propose`、`attachment_usage_propose` 或应用内 API Key |

## 代码入口与模块边界

```text
手动编辑 / 内置对话 ↔ Dartantic 协议适配 ─▶ 权限与版本校验 ─▶ 编辑事务 (EditorPatch) ─▶ 单一作品状态源 + 统一撤销栈
桌面 MCP (127.0.0.1:<port>/mcp) ─────────┘                              │
                                                                        ▼
内置生图 ─▶ 参考图解析/拉取 ─▶ 用户二次确认 ─▶ 生图接口 ─▶ 去底/采用 ─▶ 静态校验 + 真实纹理离屏试播
```

| 模块路径 | 核心职责 |
| --- | --- |
| [`lib/story_editor/shared/`](../lib/story_editor/shared/) | `EditorWorkspaceService`、`EditorPatch` 批量事务、`EditorRefTable` 稳定引用表、`SessionPermission` 权限与写租约、`CommandCatalog` 指令目录、`AgentSessionStore` 会话文件仓储 |
| [`lib/story_editor/tools/`](../lib/story_editor/tools/) | `StoryEditorToolRegistry` 单一工具注册表、`StoryEditorToolExecutor` 统一执行器（权限、版本、幂等与可选回合去重）、共享提示词 `mcpStoryEditingInstructions` |
| [`lib/story_editor/mcp/`](../lib/story_editor/mcp/) | `McpHttpServer`（回环 Streamable HTTP、协议版本协商、Host/Origin 校验、SSE 与在途取消）、`McpAuthManager`（会话、作品授权、显式编辑回合状态锁与导入白名单）、`McpHostAdapter` 契约、`EditorMcpHostController` 宿主控制器 |
| [`lib/story_editor/preview_runner/`](../lib/story_editor/preview_runner/) | `StoryPreviewService` 离屏试播与检查报告、`AudioFeatureExtractor` 音频声学特征提取（内置 WAV 解码，其余格式需注入 `ExternalPcmDecoder`） |
| [`lib/story_editor/agent/`](../lib/story_editor/agent/) | `BuiltinAgentController` 循环与压缩控制、`EditorAgentBridge` 页面桥接、`EditorAgentSessionManager` 多作品后台会话池、`AiSettingsRepository`、`ImageGenService`、`SpriteMatting`、`AgentMarkdown` 及全部 `Ak*` 界面组件 |
| [`lib/story_editor/agent/protocols/`](../lib/story_editor/agent/protocols/) | `ChatProtocolRegistry`、四协议驱动（`openaiCompletions`、`openaiResponses`、`anthropicMessages`、`googleGenerativeAi`）、`MessageTransformer` 与 `GuardedAiHttpClient` |
| [`lib/app/story_index/app_lore_provider.dart`](../lib/app/story_index/app_lore_provider.dart) | `EditorLoreProvider`（契约定义于 [`editor_lore_provider.dart`](../lib/story_editor/agent/editor_lore_provider.dart)）的随包剧情检索与原作脚本瞬态读取实现 |

模块边界要求：`StoryEngineObserver` 位于 `lib/story_player/runtime/story_engine_observer.dart`，`aiSettingsRecordUri` 与清空缓存保留集合位于 `lib/story_player/data/asset_store.dart`；`lib/story_player/` 不反向引用 `lib/story_editor/`。

## 交互与布局约定

### 面板自适应布局

`StoryEditorPage` 扣除桌面端左侧 `216px` 导航栏（`AkSideNav`，`sideNavWidth = 216`）后，按可用宽度 `W` 切换四档布局：

- `W >= 1440px`（`ultra`）：结构树、舞台与指令、属性检查器、剧情助手四栏并排；助手宽度默认 `380px`、范围 `320–480px`，拖拽松手持久化到 `PlaybackSettings.editorAgentPanelWidth`，双击分割条复位。
- `1040px <= W < 1440px`（`desktopFocus`）：打开助手时自动折叠结构树（关闭时恢复）；右侧槽位以 `36px` 切换栏在「属性」与「剧情助手」间互斥停靠，助手宽度默认 `360px`、范围 `320–440px`。
- `700px <= W < 1040px`（`mediumOverlay`）：以右侧覆盖抽屉显示，宽度取 `min(360px, W * 0.9)`（`960–1039px` 区间仍允许底层结构树与抽屉并存）。
- `W < 700px`（`phoneFullScreen`）：编辑视图与剧情助手整屏切换。

### 对话面板与输入区

- **头部与禁用规则**：编辑器通过 `_agentPanelPane()` 渲染单层 `40px` 头部（挂载 `AgentChatPanel` 时传 `showHeader: false`），左侧为 `AkPulseDot` 状态灯与当前对话标题，右侧为「历史对话」「新对话」「关闭」。同一作品同时只运行一个对话；运行中、等待确认（生图或附件用途升级）或管理历史期间，「历史对话」「新对话」与发送按钮均禁用，「关闭」始终可用。
- **消息流与折叠活动条**：主对话流展示纯净用户输入、受控 Markdown 助手正文（`markdown: 7.4.0` `ExtensionSet.gitHubFlavored`、`encodeHtml: false`，原始 HTML 按纯文本输出，图片仅渲染占位文本而不发起网络请求，链接仅走 `onLinkTap` 回调）与确认卡片。内部工具调用与试播反馈聚合为两级折叠活动条，展开单步脱敏 JSON（桥接层截断至 `4000` 字符并脱敏 `sk-...`）；流式正文按 `60ms` 节流刷新；`_AgentWorkingBanner`（含 `AkSpinner`、步进指示、`m:ss` 计时与 `AkScanBar(height: 2)`）仅在 `running` 态显示，等待确认态隐藏。
- **附件与发送**：每次最多附加 `6` 个文件，支持 `png`/`jpg`/`jpeg`/`webp`、`mp3`/`wav`/`m4a`/`ogg`、`txt`/`md`，允许无文字纯附件发送。图片与音频上限为 `32 MiB`（`maxAssetBytes`），TXT/MD 文本上限为 `2 MiB`（`maxAgentTextBytes`），控制器发送前另校验估算请求体上限 `8 MiB`（`maxEstimatedPayloadBytes`）。音频默认用途为「加入作品」，图片与文本默认用途为「理解参考」；点击芯片菜单可多选切换「理解参考 / 生图参考 / 加入作品」。附件计数仅在 `draftCount >= maxAttachments - 1` 时显示。
- **切换器与快捷键**：输入区底栏含紧凑的「供应商 · 模型」切换器（`maxWidth: 210`）、思考强度切换器（`maxWidth: 132`，仅模型配置了非空 `reasoningEfforts` 时显示）与双态「发送 / 停止」主按钮。桌面端支持 `Enter` 发送、`Shift+Enter` 换行（跳过 `Ctrl`/`Alt`/`Meta` 并保护 IME `composing` 组合态）及运行中按 `Esc` 停止；移动端不拦截回车。

### 确认卡片、摘要与历史对话

- **生图提议卡（`ImageProposalCard`）**：`pending` 态提供「拒绝 / 接受」并支持内联编辑提示词、张数（`1–4`）、尺寸与参考图；`completed` 态提供「拒绝 / 接受」（立绘/道具检测到纯色底时附带「边缘去底」，重新生成需二次确认）；`inFlight` 态提供「取消」；`failed` 态提供「重新编辑 / 跳过」；`downloadFailed` 态提供「重试下载 / 放弃」；`unknownBilling` 态提供「放弃」；`rejected`/`expired`/`cancelled` 态展示 `AkNotice` 与「关闭」。
- **附件用途升级卡（`AttachmentUsageProposalCard`）**：`pending` 态提供「拒绝 / 接受」；非 `pending` 态仅展示 `AkNotice` 状态提示，无关闭按钮。
- **变更摘要卡与回退快照**：首次 AI 写入前在 `agent_temp/<projectId>/` 保存 `rollback_<microseconds>.json` 会话前快照（上限 `5` 份）。`_buildSummaryCard` 当前渲染关闭、警告展开/收起（`warnings.length > 1`）、「播放」与「撤回本轮」（回退同 `turnId` 连续步骤）；`onCompareBeforeAfter`、`onLocateIssue`、`onLocateChanges`、`onRestoreSnapshot` 等回调虽已在组件接口上接线，但摘要卡尚未渲染对应按钮。
- **历史对话弹窗（`AgentConversationHistoryDialog`）**：单作品保留最近 `50` 条对话，条目 `>= 5` 时显示搜索框，支持恢复、重命名（最多 `60` 个 Unicode 字符）、单条删除、清空全部与新建。恢复仅还原对话上下文，不回滚作品改动；若 `workspace.revision > summary.lastProjectRevision`，在 `AgentChatPanel` 消息流顶部展示可关闭的跨版本续聊提示（`agent-chat-stale-project-notice`）。

### 后台多作品会话池与状态条

- `EditorAgentSessionManager` 按 `projectId` 隔离会话，默认并发上限 `maxConcurrentRunning = 3`。离开作品或切换顶层导航时，运行中或等待确认的任务继续执行并落盘；非聚焦的空闲会话经 `scheduleMicrotask` 安全回收。
- `EditorAgentHostHandle` 解耦顶层 `StoryLauncher` 与 `StoryEditorPage` 之间的后台任务通信。`AgentBackgroundStatusBar` 按 `awaitingConfirm > running > failed > completed`（同级按 `updatedAt` 降序、`projectId` 升序）排序，多于 1 项可展开切换；`awaitingConfirm` 按钮文案为「去确认」，其余为「返回」，活跃态尾部为「停止」，终态为关闭提示。

## 模型设置、多协议与安全边界

### 多供应商、四协议与密钥隔离

- **供应商档案与预设**：`AiChatProviderProfile` 支持维护多套配置（`id`、`name`、`protocol`、`presetId`、`baseUrl`、`allowLanHttp`、`activeModelId`、`modelProfiles`、`compat`、`capabilityCache`、`lastLatencyMs`、`sortOrder`）。`kChatProviderPresets` 提供 11 个预设：`openai`、`openai_responses`、`anthropic`、`google`、`deepseek`、`openrouter`、`siliconflow`、`moonshot`、`zhipu`、`ollama`（`requiresLanHttp: true`）与 `custom`。
- **双模式配置入口（快速配置 + 专业配置）**：
  - **快速配置（`QuickAiSetupSheet`）**：接入编辑器未配置态引导卡（`StoryEditorPage`）与设置页对话模型无供应商引导区；仅展示 `DeepSeek`（附 B 站注册与充值视频教程外链与官方控制台链接）、`Kimi / Moonshot`、`智谱 GLM` 三家精简官方平台及核对后的最新模型快照，模型下拉项旁显式以 `AkTag` 标注「支持图片 / 纯文本」，支持刷新 `/models`、误贴网址引导至专业配置；验证通过时通过 `saveChatProvider(..., setActive: true, autoEnableChat: true)` 原子开启 `chat.enabled` 并写入内置模型画像，对话底栏的模型与思考强度切换器直接复用。
  - **专业配置（`_ProviderEditorDialog`）**：保留全部 11 个预设、四协议、中转站与局域网 HTTP 能力，分为「基础连接（常显）」「模型与思考强度（折叠组）」「Token 与上下文（模型内折叠组）」与「高级兼容参数（默认收起）」；每个模型提供「拉取参数」按钮，通过 `ModelsDevCatalogService` 按需联网请求 `https://models.dev/api.json`（15s 超时、内存缓存、支持 `vendor/model` 前缀与标签后缀归一化，**不随包打包全量目录**），失败不阻塞手填且不覆盖用户手动修改过的字段。
- **模型画像（`AiModelProfile`）**：`supportsVision` 默认 `true`，`supportsThinking` 默认 `false`，支持 `reasoningEfforts` / `reasoningEffort`、`thinkingBudgetTokens`、`maxOutputTokens` 与 `contextWindowTokens`（默认 `256000`，压缩比例 `0.85`）。
- **协议驱动与 HTTP 防护**：基于 `dartantic_ai: ^3.4.2` 与 `GuardedAiHttpClient`，由 `ChatProtocolRegistry` 注册四套驱动：
  - `openaiCompletions`：支持 `maxOutputTokensField` 重命名、`openaiEnableThinking`（发 `enable_thinking: true` 并移除 `reasoning_effort`）；启用 `normalizeOpenAiSse` 规范化流式工具调用中重复的 `id`/`type`/`function.name` 并将空字符串 `finish_reason` 转为 `null`；通过 `restoreOpenAiToolSchemas` 还原非 strict 工具 Schema，避免 `dartantic_ai` 把全部可选参数强行塞入 `required`。
  - `openaiResponses`：发送 `store: false`，思考参数写入 `body['reasoning']['effort']`，并通过 `restoreOpenAiToolSchemas(..., isResponses: true)` 还原非 strict 工具 Schema 并显式设置 `strict: false`。
  - `anthropicMessages`：自动剥离末尾 `/v1`，支持 `stripAnthropicDefaultBeta` 与 `anthropicVersion`（默认 `2023-06-01`）；思考启用时移除 `temperature`，支持 `anthropicAdaptiveEffort` 与 budget 模式（`max(1024, thinkingBudgetTokens ?? 4096)`，`maxTokens >= budget + 2048`）；仅在同协议且同模型时按 `tool_use.id` 回放带非空签名的思考块。
  - `googleGenerativeAi`：发现模型时读取 `inputTokenLimit` 并过滤含 `generateContent` 的模型；互斥发送 `thinkingLevel`（`xhigh`/`max` 映射 `high`，未知值默认 `medium`）与 `thinkingBudgetTokens`（默认 `-1`）。
- **跨协议消息转换（`MessageTransformer`）**：合并多条 `system`；`supportsVision == false` 时移除图片并追加占位说明；按协议长度上限映射 `tool_call.id`（OpenAI/Responses `40`，Anthropic/Google `64`）并同步重映射 `_google_thought_signatures`；补齐非连续孤立工具响应为 `{"error":"CANCELLED_BY_USER"}`；跨协议或跨模型时剥离不兼容思考块与签名。
- **HTTPS 与同源约束**：默认要求 HTTPS，对话与生图各自提供仅限回环/私网地址的 `allowLanHttp` 明文开关。`GuardedAiHttpClient` 强制校验同源、禁用重定向（`301/302/303/307/308` 抛 `redirect_blocked`），并过滤危险自定义头（`host`、`content-length`、`transfer-encoding`、`connection`）。
- **密钥隔离与串行持久化**：对话供应商密钥存于 `story_editor_ai_chat_provider_key_v2_<sanitizedId>`（非法字符替换为 `_`），生图密钥存于 `story_editor_ai_image_api_key_v1`；仓库内无旧版密钥迁移或遗留令牌清理代码。`AiSettingsRepository` 串行化读写，修改 URL 且未提供新密钥时自动解绑旧密钥并清空能力缓存；「测试并保存」失败回滚由 `settings_page.dart` 的 `_rollbackFailedProviderSave` 执行（新建则删除，原有则连续两次恢复旧配置以保留原能力缓存并还原旧密钥）。
- **日志与错误脱敏**：对话层 `sanitizeAiText` 覆盖明文 `apiKey`、`x-api-key`、`x-goog-api-key`、`api-key`、URL `[?&]key=` 与 `Bearer`，截断至 `320` 字符；生图服务 `ImageGenService._sanitizeMessage` 覆盖明文 `apiKey`、`Bearer` 与 `sk-...`，截断至 `300` 字符。

### 图片生成与边缘去底

- **凭据隔离与接口**：生图根地址与密钥独立于对话服务。无参考图调用 `POST /images/generations`（JSON）；带参考图调用 `POST /images/edits`（`multipart/form-data`，单图字段名为 `image`，多图为 `image[]`，PNG/JPEG 发送前执行 `stripImageMetadata`）。
- **高级参数与重试策略**：`AiImageConfig` 提供 `supportsEdits`（默认 `true`）、`sendResponseFormat`（三态，`null` 时对 `gpt-image-*` 默认省略 `response_format`）与 `supportsTransparentBackground`（默认 `false`，开启且用途为 `character`/`prop` 时发送 `background: 'transparent'` 与 `output_format: 'png'`）。默认超时：生图请求 `60s`、下载 `30s`、提议 TTL `10min`、单图上限 `32 MiB`。生图失败**不做自动重试**，仅提供用户显式触发的 `retryDownload`。
- **响应解析与下载重定向**：遍历 `data[]`，优先读取非空 `b64_json`（去 `data:` 前缀），否则回退 `url`。下载时禁用自动重定向并手动跟踪最多 `5` 跳：收到 `401`/`403` 直接抛 `IMAGE_DOWNLOAD_FAILED`（`auth`）；仅与生图端点完全同源时沿用 `allowLanHttp` 并允许携带 `Bearer`，一旦发生跨源跳转即永久置 `bearerAllowed = false`。
- **边缘连通纯色去底（`SpriteMatting`）**：采样画布四边像素；若 `alpha < 250` 占比 `>= 0.05` 则判定已有透明边缘；否则取四边 RGB 中位数作为背景色，欧氏距离 `<= 18`（`cornerTolerance`）占比 `> 0.8` 判定为纯色底。去底采用四边入队的 4-连通 BFS 泛洪（默认 `tolerance = 24`、`feather = 10`），羽化像素只按线性比例降透明度而不继续扩展，保护主体内部同色细节。`SpriteMattingDialog` 滑块重算防抖 `120ms`。

### 会话与设置存储

- 非敏感 AI/MCP 设置保存在 `aiSettingsRecordUri`（`https://local.invalid/story-editor-ai-settings-v1`，`clearCache` 时保留），顶层键为 `configVersion`、`chat`、`image`、`mcp`。
- 会话文件按作品隔离：`agent_sessions/<projectId>.json`（索引，上限 `50` 条）、`agent_sessions/<projectId>/<conversationId>.json`（对话明细）、`agent_temp/<projectId>/`（回退快照与暂存），数据模型 `schemaVersion = 2`，`decode` 同时捕获 `FormatException` 与 `TypeError` 回退。普通附件与对话记录不计入作品素材配额，不进入远程备份或导出包；随 30 天回收站保留，彻底删除作品时一并清理。

## 工具契约与编辑事务

### 共享、内置与 MCP 工具矩阵

内置助手与桌面 MCP 复用 `StoryEditorToolRegistry.buildSharedToolSpecs(...)`；内置助手传 `includeSourceRead: true`、`assetImportMode: attachmentRef`、`includeEvidenceImage: false`，MCP 宿主传 `includeSourceRead: false`、`assetImportMode: filePath`、`includeEvidenceImage: true`。

| 归属 | 工具名 | 核心参数（以注册表 Schema 为准） | 行为与暴露条件 |
| --- | --- | --- | --- |
| 共享 | `source_read` | `attachmentRef` / `ref` | 仅 `includeSourceRead: true` 时暴露；读取文本附件原文（图片/音频仅返元数据） |
| 共享 | `story_read` | `view`（`outline`/`detail`/`source`/`diff`）、`ref`、`cursor`、`limit`、`compareRevision` | 读取大纲、明细、带行号映射的编译源码或版本差异 |
| 共享 | `command_catalog` | `keyword`、`category`、`command`、`commands` | 无过滤或仅按关键词/分类查询时返回紧凑索引；传 `command` 或 `commands` 返回完整参数定义与示例 |
| 共享 | `asset_search` | `keyword`、`type`、`category`、`includeMaterials`（默认 `true`）、`limit`（默认 `20`，上限 `50`）、`cursor` | 检索作品素材、授权附件/导入目录与官方素材目录（含 `online` 状态与分类分布） |
| 共享 | `asset_preview` | `assetKey`、`assetKeys`（去重最多 `9` 个）、`force`、`keyword`、`includeMaterials` | 返回差分键、尺寸或声学特征（本地/暂存音频已接入 `AudioFeatureExtractor`）；单图限宽 `480`（JPEG 72），多图拼为带编号 Contact Sheet（单格 `320×180`，JPEG 78） |
| 共享 | `story_validate` | 无 | 运行作品静态结构、分支标签与资源引用校验 |
| 共享 | `story_preview` | `route`（可选，键为 `decision` 引用） | 执行离屏虚拟时钟试播，返回轨迹、检查项、时长口径与画面摘要 |
| 共享 | `evidence_read` | `reportId`、`fromMs`、`toMs`、`frameId`、`commandRef`、`beatRef`、`includeImage` | 按引用或时间窗调取试播证据；`includeImage` 仅在 `includeEvidenceImage: true` 时暴露 |
| 共享（条件） | `lore_search` | `scope`、`sourceTypes`（`story`/`module`/`voice`/`skin`/`roguelike`/`music`/`comic`）、`query`、`chapter`、`groupType`、`speaker`、`personId`、`formId`、`lineTypes`、`sort`、`limit`、`maxHitsPerStory` | 仅注入 `EditorLoreProvider` 时暴露；`query`/`chapter`/`groupType`/`speaker`/`personId`/`formId`/`sourceTypes` 至少填一项；只读检索随包剧情、人物档案、模组、语音、时装、集成战略，以及塞壬唱片与《泰拉记事社》官方漫画目录元数据。`scope=dialogue` 或传剧情专属过滤时默认不混入扩展档案；`formId` 仅适用于 `module`/`voice`/`skin`（省略 `sourceTypes` 时自动收敛至这三类）或 `scope=character`，与剧情范围/过滤冲突时报错。返回结果包含 `totalHits`、`searchedSources`/`skippedSources`、真实 `source`（`local_bundle`/`remote_cache`/`mixed`），零命中时附带 `notices` 提示检索结果为空与目录读取入口；每条 `extraHits` 附带可直接传给 `lore_read` 的精准 `readArgs`（含 `entryId`） |
| 共享（条件） | `lore_read` | `target`（`story`/`character`/`roguelike`/`music`/`comic`）、`storyPath`/`personId`/`formId`/`topicId`/`entryId`/`albumCid`/`songCid`/`comicCid`/`episodeCid`、`section`、`view`（`text`/`raw`）、`startPage`/`pageCount`/`pageNumbers`/`includeImages`/`detailMode`（`sheet`/`single`）与分页参数 | 注入 `EditorLoreProvider` 后可用。优先使用搜索结果中的 `readArgs`，详见下方档案查询与分页约定。 |
| 共享（写权限） | `asset_import` | 内置：`attachmentRef`；MCP：`filePath`（必填）、`name`（可选） | 校验魔数、图片尺寸与配额后暂存并返回 `assetRef`；MCP 端须处于活跃编辑回合，否则返回 `EDIT_SESSION_REQUIRED`（打断返 `EDIT_INTERRUPTED`，超时返 `EDIT_SESSION_TIMEOUT`） |
| 共享（写权限） | `story_patch` | `operations`（必填）、`baseRevision`（必填）、`requestId`、`dryRun` | 预演或提交批量事务，支持 `requestId` 幂等校验（内容不同抛 `REQUEST_ID_CONFLICT`）；MCP 端（含 `dryRun`）须处于活跃编辑回合，未开启返 `EDIT_SESSION_REQUIRED`，被「停止并接管」打断返 `EDIT_INTERRUPTED`，空闲超时返 `EDIT_SESSION_TIMEOUT` |
| 内置专用 | `attachment_usage_propose` | `attachmentRef`（必填）、`targetBeatRef`、`assetCategory`、`reason` | 仅 `canWrite` 时暴露；固定请求将附件用途升级为作品素材并暂停等待用户确认 |
| 内置专用 | `image_propose` | `targetBeatRef`、`prompt`、`usage`（必填）；`size`、`count`（`1–4`）、`quality`、`references` | 仅 `canWrite` 且生图已启用并填妥地址/模型时暴露；仅创建本地待确认提议，绝不自动请求生图 |
| MCP 专用 | `story_status` | 无 | 返回服务状态、协商协议版本、绑定作品、授权摘要与当前编辑回合状态（使用 `toPublicJson` 剥离租约凭证） |
| MCP 专用 | `story_edit_session` | `action`（`begin`/`end`）、`projectId`（可选）、`reason`（可选编辑说明） | 开启或结束绑定作品的编辑回合；`begin` 成功后应用内显示「外部编辑中」并允许随时「停止并接管」；`end` 或空闲 5 分钟自动释放回合（超时后再写返 `EDIT_SESSION_TIMEOUT`）；用户打断的旧回合后续写入与 `end` 返回 `EDIT_INTERRUPTED`，需经用户同意后重新 `begin` 开启新回合 |
| MCP 专用 | `story_open` | `projectId`（可选） | 绑定已授权作品到当前会话，不自动开启编辑回合；省略时自动选择当前编辑器作品或唯一授权作品；返回前剥离 `leaseToken`/`workspaceSessionId` |
| MCP 专用 | `story_focus` | `projectId`、`sceneRef`、`beatRef`、`commandRef` | 在编辑器中定位到指定幕、分镜或指令 |
| MCP 专用 | `story_undo` | `projectId`、`expectedBaseRevision` | 仅处于活跃编辑回合时可用，未开启时返回 `EDIT_SESSION_REQUIRED`；撤销当前 MCP 会话在绑定作品上的最近一次批次（中间有其他编辑则拒绝） |

`kMcpForbiddenTools = {'image_propose', 'attachment_usage_propose'}` 在 MCP 工具列表与调用分发层双重拦截。

### 档案查询与分页

Agent 与 MCP 共用 `LoreReadLocator` 和 `StoryEditorToolExecutor`。读取搜索命中时优先原样传入 `readArgs`。入参中的 `null`、空字符串与空数组按未提供归一化处理；混用其他目标的非空字段、精确读取时同时传正数游标、视图与锚点冲突等情况会聚合全部问题一次性返回 `INVALID_OPERATION`，并附带当前 `target` 的 `allowedFields` 与最小示例。已有的剧情、人物、集成战略和媒体未找到错误码保持兼容。

| 目标 | 定位与边界 |
| --- | --- |
| `story` | `storyPath` 必填。文本用 `anchorLineIndex`，原始脚本可用 `anchorCommandIndex`。原始脚本只在内存中缓存最近 8 篇，瞬态下载超时 15 秒，失败时回退随包文本。 |
| `character` | `personId` 必填。默认 `all` 返回档案、出场及 `extraCounts`。出场按人物合并，单独请求 `appearances` 不接受 `formId`。形态归属错误返回 `FORM_MISMATCH`。 |
| 人物扩展 | `modules`、`voices`、`skins` 可按 `entryId` 精确读取。跨形态重名时返回 `AMBIGUOUS_ENTRY` 与可用形态，补充 `formId` 后重试。未命中返回 `RESOURCE_NOT_FOUND`。多形态语种按 `voiceLangsByForm` 分组。 |
| `roguelike` | 不传 `topicId` 返回主题列表。指定条目或非摘要分区时须传主题。传入 `topicId` 与 `entryId` 可省略分区，自动在藏品、小队和结局中查找。 |
| `music` | `albumCid` 读取专辑简介与曲目，`songCid` 读取单曲及 LRC 歌词。同时指定时校验归属。 |
| `comic` | 通过 `comicCid` 获取简介和话数。详情缓存 30 分钟，支持离线回退。读页须同时传 `episodeCid`，越界返回 `INVALID_OPERATION`。支持视觉时，`sheet` 返回最多 6 页的对照拼图，`single` 返回单页图。 |

人物、集成战略和媒体列表由 Provider 根据最终 JSON 的 16,000 字符预算决定页长。沿用相同查询条件，把 `nextCursor` 作为下一页的 `cursor`，省略 `nextCursor` 表示结束。单条超长时优先保留定位字段并标记 `truncated`。执行器不会删除已分页的条目，无法在预算内返回时报告 `RESULT_TOO_LARGE`。剧情文本按实际返回的完整行更新 `nextStartIndex`，原始脚本按指令更新 `nextCommandIndex` 和 `endCommandIndex`。检索结果、非分页档案和歌词仍支持裁剪。


### `story_patch` 操作集与稳定引用

作品公开 JSON 不含场景、分镜与指令 ID，`EditorRefTable` 在会话侧维护稳定引用（移动保留、复制新建、删除失效、重导无法对齐则整表重置）。`story_patch` 支持以下 17 个 `op`：

| 类别 | 操作名 | 关键约束 |
| --- | --- | --- |
| 作品与结构 | `set_metadata`、`rename`、`insert_scene`、`insert_beat`、`move`、`duplicate`、`remove`、`set_marker` | 支持 `before`/`after`/`index` 与批内 `tempRef`；`set_marker` 仅接受 `amber`/`red`/`cyan`/`green`/`purple`；禁止空作品与空幕 |
| 指令编排 | `insert_commands`、`update_args`、`replace_command`、`replace_raw` | `insert_commands` 传入 `before`/`after` 锚点时可省略 `beatRef`；裸字符串退化为 `raw` 时直接拒绝，需显式传 `{raw: "..."}`；`update_args` 支持 `unset` 或 `null` 删除键 |
| 剧本与对白 | `import_script`、`insert_dialogues` | 复用作品拆镜逻辑或批量插入对白 |
| 素材绑定 | `attach_asset`、`replace_asset`、`rename_asset` | `attach_asset` 校验魔数并按探测格式补齐/替换显示名后缀，按键去重不重复扣配额；`rename_asset` 仅改显示名不改键 |

### 执行器、写租约与对话循环

- **执行器与版本同步**：`StoryEditorToolExecutor` 提供 `enableTurnDedupe` 开关（内置助手默认 `true`，MCP 显式传 `false`），控制同轮 `asset_preview` 重复拉图与 `lore_*` 同参重复提示。写前均检查 `isWriteLeaseValid()`，在异步钩子（`onBeforePatchApply` / `onBeforeFirstWrite`）后二次复核 `isActive()` 与写租约；缺失 `baseRevision` 直接返回 `INVALID_OPERATION`，版本不一致返回 `REVISION_CONFLICT`。
- **循环控制**：`BuiltinAgentController` 不设固定外层总轮次上限。关键常量：`maxRevisionsPerIssue = 3`、`maxUnchangedVerdicts = 2`（仅阻断项非空且判定签名重复时早停）、`maxRetriesOnTransientError = 2`（`300ms * retries` 退避；鉴权失败、非法 URL 与模型不兼容不重试）、`progressReportIntervalTurns = 12`（连续静默工具轮次达阈值时临时向请求尾部注入 `[进度同步提示]`，不落盘）。
- **上下文压缩与试播帧瘦身**：默认触发阈值为 `256000 × 0.85 = 217600` tokens（优先按服务端 `promptTokens` 加增量估算）。压缩（`keepRecent: 10`）仅在请求构造期以 `_contextSummary` + `_compressedMessageCount` 替代早期消息，切分点不会拆散 `tool` 响应组；落盘 `messages` 始终保留原文。试播帧在后台 Isolate 编码为质量 `80` 的 JPEG（失败回退 PNG），单轮内最多保留最近 `2` 条带图 `previewFeedback`，新一轮用户消息启动时剥离历史试播帧图片。
- **多生图排队**：同一轮多个 `image_propose` 进入 `_queuedImageProposals` 队列逐张确认；拥有全作品写许可时，采用生成图后自动 `attach_asset` 落入作品素材库。
- **提示词复用**：`builtin_story_editing_prompt.dart` 复用 `lib/story_editor/tools/story_editor_prompts.dart` 中的 `mcpStoryEditingInstructions`，并叠加内置端专属规则（如 `attachment_usage_propose` 与长任务阶段同步）；桌面 MCP 服务端则使用 `mcpServerEditingInstructions`（在 `mcpStoryEditingInstructions` 后追加 `mcpEditingTurnInstructions` 编辑回合契约）。

## 桌面端 MCP 服务

- **监听与协议**：`McpHttpServer` 仅绑定 `InternetAddress.loopbackIPv4`（`shared: false`），默认端口 `38471`（允许 `0` 或 `1024–65535`），端点为 `http://127.0.0.1:<port>/mcp`。默认协议版本 `2025-11-25`，支持列表 `['2025-03-26', '2025-06-18', '2025-11-25']`；`initialize` 原样回显受支持版本否则回退默认版本，非 `initialize` 请求携带不受支持的 `mcp-protocol-version` 头时返回 HTTP `400`。请求体上限 `8 MiB`（超限返回 `413`），`GET /mcp` SSE 保活间隔 `15s`。
- **本机无令牌安全边界**：桌面端面向个人本机使用，**已移除 Bearer Token 鉴权**。当前边界由回环绑定、`Host` 校验（仅 `127.0.0.1`/`localhost` 且匹配实际端口）、`Origin` 校验（缺失或 `http` 回环根路径且无 `userInfo`/`query`/`fragment`）、高熵 `Mcp-Session-Id`（`mcp_` + 24 字节 `Random.secure()` base64url，不接受客户端自带 ID）、按作品授权与导入目录真实路径白名单（`resolveSymbolicLinksSync()` + 严格前缀匹配，拒绝 `..`/NUL/符号链接逃逸）构成。
- **精简配置与备份关系**：`AiMcpConfig` 仅保留 `enabled`、`port`、`authorizedProjectIds`、`allowedImportDirs`（旧版 `authorizedProjects` Map 读取时自动迁移，旧只读项按当前模型升级为可写）。客户端复制配置仅含 `type: "http"` 与回环 `url`：

```json
{
  "mcpServers": {
    "arkarchive": {
      "type": "http",
      "url": "http://127.0.0.1:38471/mcp"
    }
  }
}
```

  `AiSettings.toJson()` 与备份快照 `exportSnapshot()` 会包含 `mcp` 字段元数据，但 `importSnapshot()` 在覆盖与合并两种模式下均保留本机 `local.mcp`。
- **工作区共享与生命周期**：`EditorMcpHostController` 优先复用编辑器桥接提供的共享 `EditorWorkspaceService`（避免双重递增 `revision`）；对非当前打开作品使用自管工作区（通过 `_openingWorkspaces` 去重与 `_pendingManualProjects` 窗口对账），后台落盘经 `_backgroundWrites` 按作品串行执行并复核代际、删除态与授权。软删除、彻底删除与 30 天过期清理均先调用 `prepareForProjectDeletion`（取消在途请求、吊销授权、等待后台落盘）；备份恢复前 `BackupSettingsPanel.onBeforeRestore` 调用 `prepareForExternalReload`（递增代际、取消全部在途请求、释放租约并等待后台落盘）。
- **设置与协作入口**：`McpSettingsPanel` 提供服务开关与状态、复制地址/配置 JSON、默认折叠的端口设置、按作品授权管理、本地导入目录白名单与活跃会话控制（编辑中会话可「停止并接管」，任意已连接会话可「断开」），区块与控件说明收进 `AkHelpTip` 图标浮层；编辑器顶栏提供紧凑图标按钮 `McpEditorToolbarChip`、快捷授权弹窗及协作横幅 `McpActiveCollaborationBanner`。外部客户端必须先调用 `story_edit_session(action="begin")` 开启编辑回合，应用内才显示「外部编辑中」并允许「停止并接管」；点击「停止并接管」只打断当次编辑回合（作废旧回合，原会话后续写入返回 `EDIT_INTERRUPTED` 并提示用户），不会把作品授权永久锁成只读，用户允许后外部 MCP 可再次 `begin` 开启新回合；编辑回合在 `story_edit_session(action="end")` 或空闲 5 分钟后自动释放。彻底断开某客户端使用「断开」，彻底禁止访问某作品使用「作品授权开关」。

## 离屏试播与校验约定

- **渲染与时长口径**：`StoryPreviewService` 由工具层固定按 `960×540`、`maxFrames: 6`、`PreviewPlaybackSettings(typingIntervalMs: 1, autoWaitSeconds: 0.02)`、`sampleRouteEnd: true` 执行；`PreviewStagePreparer` 超时保护为 `12s`。无可见资源或存在缺失纹理警告时跳过截图并置 `framesRenderedWithAssets: false`，避免全黑假帧误导模型。报告输出 `autoSweepMs`、`fixedDelayMs` 与 `estimatedReadingSeconds`（当前 `totalDurationMs` 与 `autoSweepMs` 输出同值）。
- **三层交付校验**：
  1. **交付阻断**：编译失败、必需本地资源确定缺失、必要分支目标不可达、无法推进的死循环，以及违背用户明确可测要求。
  2. **非阻断演出提示（`warning`）**：`SUBTITLE_OVERLAPS_DIALOGUE`（复用 `StageFramePainter.subtitleIntersectsDialogue` 检测字幕与底部对白框相交）与 `SPEAKER_FOCUS_MISMATCH`（在场可见立绘 `>= 2`、无遮罩/全屏不透明插图且说话人可唯一匹配槽位时触发）。
  3. **任务导向剧情自检**：结合逐镜出入口继承状态与创作意图核对时空连续性、改编保真度与结尾落点，允许合理静默、硬切、画外音与反应镜头。

## 已知限制与后续待办

以下条目均为当前代码中仍真实存在的边界或待加固项，按模块归类：

- **备份与恢复协同**：
  - 远程备份 GC（`lib/app/backup/backup_service.dart` `_cleanupStaleRemoteObjects`）在提交新清单后立即删除未被本机新清单引用的远端对象，无保留宽限期，存在多设备并发覆盖/上传竞态风险。
  - `BackupSettingsPanel.onBeforeRestore` 目前仅调用 `mcpHostController.prepareForExternalReload()`；内置助手的 `requestStopAll()` 仅在恢复完成后（`story_launcher.dart`）异步调用，且编辑器 `_writes` 队列未在恢复写盘前等待。
- **桌面 MCP 安全与并发边界**：
  - 免令牌模式下，`McpSettingsPanel` 仅在「启用桌面 MCP 服务」说明图标中提示监听回环地址，尚未明示「启用期间本机任何进程均可无凭据访问已授权作品」。
  - `authorizeProject` 在 `latest.isProjectAuthorized` 时无条件移除 `_deletingProjects` 标记；`handleProjectDeleted` 更新持久化配置后未重新同步 `auth.revokeProject`；软删除 `_applySoftDelete` 在 `prepareForProjectDeletion` 之前捕获 `deleted` 快照（等待期间落盘的最后一笔补丁内容可能被覆盖，`deletedAt` 仍保留）。
  - `EditorMcpHostController` 的 `onPatchCommitted` 闭包未校验 `_managed[projectId]` 是否仍为原 entry；`_McpProjectAuthDialog` 未实现 `didUpdateWidget`，打开期间外部配置变化不会同步；两个 MCP 会话可互相静默抢占写租约（含 `dryRun`）；`requestId` 重放可能重复触发 `onPatchCommitted`。
  - `McpHttpServer` 尚无会话/SSE 数量上限与空闲回收、请求体读取超时与错误文案脱敏（仍回传内部异常原文）；`notifications/tools/list_changed` 向同会话全部 SSE 流广播；作品撤权不取消在途读请求；`mcp_http_server.dart` 仍留有不可达的 `HttpStatus.unauthorized` 分支，`mcp_auth.dart` 有重复注释行。
- **内置助手运行时与摘要卡**：
  - 缺乏重复同参只读调用与连续 `story_patch` `INVALID_OPERATION` 的早停熔断；`test/story_editor/agent_eval/eval_config.dart` 允许 `caseTimeoutSeconds = 0`。
  - 用户附件图片未做缩放压缩，在内存中双拷贝且 token 估算固定按 `1000` 计算；`writeConversation` 写盘前未复核删除状态；`command_catalog` 的 `commands` 与 `unknownCommands` 缺少数量上限。
  - `_buildSummaryCard` 尚未渲染已接线的 `onRestoreSnapshot`、`onCompareBeforeAfter`、`onLocateChanges` 与 `onLocateIssue` 操作按钮。
- **生图与下载安全**：
  - `ImageGenService` 下载链接仍缺 DNS 解析后 IP 校验、`url.userInfo` 拦截、流式硬总超时、非 2xx `drain` 超时、`b64_json` 解码前长度预检以及生图响应 `toBytes()` 字节上限。
  - `/images/edits` Multipart 未显式设置 `contentType`，`stripImageMetadata` 尚未处理 WebP 与 JPEG EXIF 转正；`_sanitizeMessage` 未覆盖 `x-api-key` 与 `?key=`。
- **共享内核、试播与其它**：
  - `syncExternalProject` 仅通过 `_refs.matches(next)` 比对数量不比对内容；`applyPatch` 先修改内存再等待落盘；`FileAgentSessionStore` 使用固定 `.tmp` 临时文件名（同作品由 `_queues` 串行）且无 v1→v2 迁移。
  - `replace_asset` 尚未处理旧版 `character.name2`，作用范围外仅发出警告；`EditorWorkspaceService._snapshots` 淘汰条件 `if (oldest != 0)` 恒假；`requestRecords`、`_batches`、`StoryPreviewService._reports` 与 `evidence_read` 轨迹切片无容量上限；`totalDurationMs` 与 `autoSweepMs` 同值；官方素材目录缺 `fx` 分类；`EditorWorkspaceService` 的 `filePath` 导入分支本身无界读文件（MCP 服务端走宿主有界读取）。
  - `.github/workflows/build.yml` 的 `check` 任务未设置 `timeout-minutes`；`test/story_editor/agent/ai_settings_test.dart` 中 `exportSnapshot` 测试用例标题与其断言不符。
  - 离线打标脚本 `tool/editor_materials/tagger.dart` 在 `!overwriteCurated` 时仍会覆盖已有人工 `summary` 与 `tags`。
- **尚未完成实机冒烟的平台边界**：macOS Universal 签名与运行、Linux `.deb`/`.tar.gz`/`AppImage` 实机接入、Android 真机多选附件与后台恢复、桌面端外链拉起浏览器。

## 修改后的验证

```sh
# 静态分析
flutter analyze

# 核心共享层、工具、试播、MCP 与内置助手测试
flutter test test/story_editor/shared/ test/story_editor/preview_runner/ test/story_editor/mcp/ test/story_editor/agent/

# 检查行尾与尾随空白
git diff --check
```

改动 `lib/app/backup/` 或设置持久化时，同步运行 `test/app/backup_*_test.dart`、`test/app/settings_platform_test.dart` 与 `test/story_player/data/cache_control_test.dart`。无头 Agent 评估跑道说明见 [`test/story_editor/agent_eval/README.md`](../test/story_editor/agent_eval/README.md)。

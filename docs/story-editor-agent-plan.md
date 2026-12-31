# 剧情编辑器 AI 创作方案与代码审查清单（历史方案与审查记录）

本文记录「方舟档案室」剧情编辑器内置对话 Agent 与桌面端本机 Streamable HTTP MCP 的创作架构、工具与安全契约、离屏试播校验标准，以及基于 `feat/story-editor-agent` 分支的历轮全量代码审查结果与待修复项。手动编辑、试播和打开已保存作品不依赖任何模型服务或 MCP；内置剧情助手与桌面 MCP 均默认关闭、可独立启用。

| 入口 | 目标平台 | 用户配置项 | 职责边界 |
| --- | --- | --- | --- |
| 内置剧情助手 | Windows、macOS、Linux、Android | 对话模型服务 URL 与 API Key；需要生图时独立配置生图服务 URL 与 API Key | 应用管理对话循环、实时直改当前作品、后台多作品会话池、离屏试播与统一撤销栈；生图与附件用途升级须经用户在应用内二次确认 |
| 桌面外部 Agent（MCP） | Windows、macOS、Linux | 桌面端启用本机 Streamable HTTP 服务（`127.0.0.1:<port>/mcp`，免 Bearer Token），复制精简配置至外部客户端，并在设置页或编辑器顶栏小图标按钮按作品开启授权（授权即默认可写） | 与内置助手共用 `lib/story_editor/tools/` 单一工具注册表与执行器，实时共享编辑器工作区与统一撤销栈；不暴露 `image_propose`、`attachment_usage_propose` 或应用内 API Key |

---

## 1. 创作流程与界面交互

### 1.1 内置剧情助手（实时直改与统一撤回）

1. **打开与自适应布局**：用户从「本地作品」新建或打开作品后展开「剧情助手」。编辑器按扣除 `216px` 全局导航栏后的可用宽度 `W` 切换四档布局，消除多栏挤压与走带条溢出：
   - `W >= 1440px`（超宽屏）：结构树、舞台与指令、属性检查器、剧情助手四栏并排，助手面板支持拖拽调宽并持久化到 `PlaybackSettings.editorAgentPanelWidth`。
   - `1040px <= W < 1440px`（常规桌面）：自动临时折叠结构树（关闭助手时恢复），右侧槽位由「属性」与「剧情助手」互斥停靠，保证中间舞台与指令区获得 `680–1080px` 宽度。
   - `700px <= W < 1040px`（中窄屏）：助手以右侧 `360px` 覆盖抽屉打开，不挤压底层工作台。
   - `W < 700px`（窄屏与移动端）：编辑视图与剧情助手整屏切换。
2. **纯净对话流与折叠活动条**：面板采用单层 `40px` 顶栏（左侧脉冲状态灯 `AkPulseDot` 与标题，右侧提供「历史对话」「新对话」「关闭」）。每部作品同一时间只运行一个对话。从发送到任务结束或手动停止，包括等待用户确认期间，历史和新建入口均禁用。恢复历史期间也不能发送新消息。主对话流只展示纯净用户输入（隐藏内部编辑器上下文与附件 ID 尾注）、受控 Markdown 助手正文（基于 `markdown` GFM AST 与 `Ak*` 组件渲染，禁止原始 HTML 与远程图片请求）以及待确认卡片。内部工具调用与自动试播反馈统一聚合为默认折叠的「执行活动条」，支持两级展开查看中文步骤、试播缩略图与脱敏 JSON；流式生成期间按 `60ms` 节流刷新正文，底部工作横幅通过 `AkScanBar` 与实时工具名反馈进度。
3. **一体式输入区与多选附件**：底部输入区支持多选添加最多 6 个本地文件（PNG/JPEG/WebP 图片、MP3/WAV/M4A/OGG 音频、TXT/MD 剧本，单项上限 `32 MiB`），允许无文字纯附件发送。图片默认标为「理解参考」，音频默认标为「加入作品」，支持在附件芯片上切换「理解参考 / 生图参考 / 加入作品」。输入区底部提供当前模型的思考强度快捷切换器（仅开启思考且已配置候选档位时显示）以及单一双态「发送 / 停止」主按钮；桌面端支持 `Enter` 发送、`Shift+Enter` 换行（需保护中文输入法组合态）和运行中按 `Esc` 停止。
4. **二元暂停确认**：凡需暂停等待用户决策的卡片（生图请求确认、生图结果采用、附件从「理解参考」升级为「加入作品」确认），底部主操作统一收敛为 **「接受」** 与 **「拒绝」** 两个按钮。
5. **实时直改与轻量摘要**：每次 `story_patch` 成功后立即同步更新当前打开的 `EditorProject`、舞台画面与结构树高亮（温和自动跟随在用户未聚焦输入框时生效），并按「单次 `story_patch` 一步」压入编辑器左上角统一撤销栈（`Ctrl/Cmd+Z`）。首次产生 AI 写入前，应用在 `agent_temp/<projectId>/` 静默保存会话前快照（最多保留 5 份）。仅当本轮实际修改了作品时，末尾才展示可关闭的轻量「本轮变更摘要」卡（提供「播放」与一键回退同 `turnId` 连续步骤的「撤回本轮」）。
6. **后台持续运行与一键返回状态条**：按作品 ID 隔离的会话池保留运行中或等待确认的对话，离开作品或切换顶层菜单不中断，补丁持续落盘，空闲会话自动回收；并发上限默认 3 个作品。底部轻量状态条与导航角标汇总非可见任务，支持一键返回、停止与关闭提示；软删除、彻底删除或备份恢复前安全中止对应后台会话。

---

## 2. 设置、模型能力与安全边界

### 2.1 对话模型多供应商与多协议适配

- **多供应商卡片与预设（CC Switch 交互风格）**：对话模型支持维护多套 `AiChatProviderProfile` 供应商档案（支持从 `provider_presets.dart` 预设一键创建：OpenAI、OpenAI Responses、Anthropic Claude、Google Gemini、DeepSeek、OpenRouter、硅基流动、智谱 GLM、Kimi、Ollama 与自定义供应商），提供协议筛选、一键热切换、模型快切菜单、单卡独立测速/探测、复制与确认删除；剧情助手底栏同时提供紧凑的「供应商 · 模型」快捷切换器（运行中禁用，切换不清空对话历史，切至纯文本模型且草稿含图时展示提醒）。
- **四协议适配内核（`lib/story_editor/agent/protocols/`）**：复用 `dartantic_ai 3.4.2` 内置模型并结合 `GuardedAiHttpClient` 拦截器，通过 `ChatProtocolRegistry` 适配 `openaiCompletions`、`openaiResponses`、`anthropicMessages`（剥离末尾 `/v1` 防 `/v1/v1`，按 `tool_use` ID 回放签名思考块，支持剥离默认 `anthropic-beta` 与 Bearer 覆写）与 `googleGenerativeAi`（支持 `/v1beta`、`/v1`、读取 `inputTokenLimit`，互斥发送 `thinkingLevel` 与 `thinkingBudgetTokens`）。`MessageTransformer` 在跨协议或跨模型切换时自动剥离不兼容思考签名、按协议上限映射 `tool_call.id`、合并多条 `system`、补齐非连续孤立工具响应并在纯文本模型下剥离图片字节。
- **密钥隔离与串行持久化**：每个供应商 API Key 独立保存在 `story_editor_ai_chat_provider_key_v2_<sanitizedId>`（分支未发版，`legacy_default` 迁移与 v1 兼容已于 `6164b0d` 移除）；`AiSettingsRepository` 内部串行化所有读写，修改某供应商 URL 时先解绑旧密钥再重新读取，测试并保存失败时完整回滚原配置与密钥状态（原无密钥时清理本次被拒密钥）。异常与日志脱敏覆盖明文 Key、`Bearer`、`x-api-key`、`x-goog-api-key` 与 `?key=`。
- **单模型画像（`AiModelProfile`）**：支持按协议调用模型列表弹窗批量导入（自动预填服务声明的 `inputTokenLimit`），每模型独立保存 `supportsVision`（默认 `true`）、`supportsThinking`、自定义 `reasoningEfforts` / `reasoningEffort`、`thinkingBudgetTokens`、`maxOutputTokens` 与 `contextWindowTokens`（默认 `256K`，按 `85%` 触发历史压缩）。
- **连接诊断**：单卡「测试连接」与弹窗「测试并保存」依次校验鉴权、无副作用工具调用往返与合成图视觉识别，记录带 `protocol` 的 `ModelCapabilityCache` 与 `lastLatencyMs`；失败不覆盖原可用配置。

### 2.2 图片生成服务（可选）

- **独立凭据与双接口适配**：生图 API 根地址与密钥（`story_editor_ai_image_api_key_v1`）与对话服务完全隔离，同域名也不自动共用。无参考图调用 `POST /images/generations`（JSON）；带参考图调用 `POST /images/edits`（`multipart/form-data`，单图字段名为 `image`，多图统一为 `image[]`，发送前校验格式并清理图片元数据）。
- **高级兼容策略**：提供默认收起的「高级参数」（是否支持 `/images/edits`、`sendResponseFormat` 三态控制并对 `gpt-image-*` 默认省略 `response_format`、是否支持透明背景 `background: "transparent"`）。生图失败**不做自动重试**，将 HTTP 状态码与脱敏错误返回给对话模型判断，任何新请求必须重新经用户二次确认。
- **响应解析与安全下载**：逐项解析 `data[]`，优先读取非空 `b64_json`（兼容去除 `data:` 前缀），为空时回退读取 `url`。下载外部 `url` 时默认拒绝内网、回环和云元数据地址，限制单图 `32 MiB` 与超时，禁用自动重定向并手动校验每跳地址（最多 5 跳，`401/403` 带 `Location` 直接报错）：仅与已配置生图端点完全同源时允许沿用端点协议策略并携带 Bearer 密钥；一旦发生跨源跳转，永久剥离后续各跳的 Bearer 令牌。
- **边缘连通纯色去底**：针对立绘/道具生成图，检测四角与边缘像素；若为非透明纯色底，提供基于四连通边缘泛洪与羽化的本地去底预览，保护角色主体内部的白色细节。

### 2.3 平台差异、局域网放行与会话存储

- **HTTPS 默认与局域网明文开关**：默认要求 HTTPS；对话与生图设置各自提供显式开启的本地/局域网 `http://` 放行开关（仅限回环与私网地址，展示明文传输风险警告，严禁明文 HTTP 访问公网或云元数据地址）。`GuardedAiHttpClient` 对对话请求强制校验同源并拒绝任何重定向。
- **作品级会话存储**：非敏感 AI 设置保存在 `aiSettingsRecordUri`（`https://local.invalid/story-editor-ai-settings-v1`，清空媒体缓存时保留）。每部作品的索引和工作区状态保存在 `agent_sessions/<projectId>.json`，每条对话保存在 `agent_sessions/<projectId>/<conversationId>.json`，临时附件位于 `agent_temp/<projectId>/`。普通附件和对话历史不计入作品素材上限，不进入远程备份或导出作品包；随作品 30 天回收站保留，彻底删除作品时一并清除。

---

## 3. 核心架构与模块职责

```text
手动编辑 (_change) / 内置对话 ↔ Dartantic 适配层 ─▶ 权限与版本检查 ─▶ 编辑事务 (EditorPatch) ─▶ 单一作品状态源 + 统一撤销栈
                                                                           ▼
内置生图 ─▶ 参考图解析/拉取 ─▶ 用户二次确认 ─▶ 生图接口 ─▶ 去底/采用 ──▶ 静态校验 + 真实纹理离屏试播
```

| 模块路径 | 核心职责 |
| --- | --- |
| [`lib/story_editor/shared/`](../lib/story_editor/shared/) | `EditorWorkspaceService`、`EditorPatch` 批量编辑事务、`EditorRefTable` 稳定引用表、`SessionPermission` 权限与写租约、`CommandCatalog` 指令目录（支持紧凑索引）、`EditorMediaProbe` 魔数探测、`AgentSessionStore` 会话文件仓储 |
| [`lib/story_editor/preview_runner/`](../lib/story_editor/preview_runner/) | `StoryPreviewService` 离屏试播与检查报告、`PreviewStagePreparer` 按需准备真实纹理舞台、执行观察者 `StoryEngineObserver` 定义在播放器层 `lib/story_player/runtime/`、`AudioFeatureExtractor` 音频声学特征提取 |
| [`lib/story_editor/agent/`](../lib/story_editor/agent/) | `BuiltinAgentController` 工具循环与压缩控制、`DartanticChatModelAdapter` / `GuardedAiHttpClient`（含流式 SSE 重复 `tool_call.id` 规范化与 `reasoning_effort` 注入）、`ImageGenService`、`SpriteMatting`、`EditorAgentBridge` 页面桥接及全部 `Ak*` 界面组件 |
| [`lib/story_editor/tools/`](../lib/story_editor/tools/) | `StoryEditorToolRegistry` 单一工具注册表（共享 / 内置专用 / MCP 宿主工具面）、`StoryEditorToolExecutor` 统一执行器（权限、版本与幂等复核）、共享创作指导与 MCP 提示词 |
| [`lib/story_editor/mcp/`](../lib/story_editor/mcp/) | `McpHttpServer` 本机 Streamable HTTP 服务端（回环绑定、Host/Origin 校验、协议版本协商、会话追踪与在途取消）、`McpAuthManager` 会话 / 按作品授权与导入白名单、`EditorMcpHostController` 宿主控制器（工作区绑定、写租约、生命周期与后台落盘串行队列）、`McpHostAdapter` 工具路由 |
| [`lib/story_editor/agent/editor_agent_session_manager.dart`](../lib/story_editor/agent/editor_agent_session_manager.dart) | `EditorAgentSessionManager` 按 `projectId` 隔离的多作品后台会话池、并发上限（默认 3）、非可见终态通知与微任务安全空闲回收；`EditorAgentHostHandle` 为顶层 `StoryLauncher` 与 `StoryEditorPage` 间的解耦通信句柄（导航角标计数、一键返回、停止、关闭提示、备份恢复前全量中止） |
| [`lib/story_editor/agent/agent_background_status_bar.dart`](../lib/story_editor/agent/agent_background_status_bar.dart) | `AgentBackgroundStatusBar` 基于 `Ak*` 组件的紧凑底部状态条，按 `awaitingConfirm > running > failed > completed` 优先级排序，支持多任务展开 |

### 3.1 写租约、双向同步与循环控制

- **写租约与接管**：同一作品允许多个只读会话，同时仅允许一个写入者（`manual` / `builtinAgent`）。接管或撤权立即递增代际并作废旧会话写许可，即使 `baseRevision` 未变也拒绝迟到写入。
- **双向版本同步**：作者手动编辑、撤销或重做通过 `syncExternalProject` 推进 `workspace.revision` 并使旧试播报告失效；AI 写入前比对 `baseRevision`，不一致时返回 `REVISION_CONFLICT` 驱动模型重新 `story_read`。运行中用户触发左上角撤回时，先自动停止当前 AI 运行再执行回退。
- **无固定轮次上限与增量 Token 压缩**：内置循环不设硬编码窄轮次上限，保留无工具调用自然结束、用户停止、鉴权失败即停、瞬断有界退避，以及同一阻断问题最多修订 3 次 / 连续判定无变化早停。上下文接近 `compressTriggerTokens` 时，优先依据服务端 `promptTokens` 加增量估算触发压缩：**会话文件 `messages` 永久保留完整原文**，压缩摘要与已压缩水位独立保存，仅在构造模型请求时替换早期历史，并确保切分点不拆散同轮 `assistant(toolCalls)` 与配对的 `tool` 响应。
- **试播帧跨轮瘦身与多生图排队**：内置助手回传给视觉模型的试播帧在后台编码为质量 `80` 的 JPEG（失败回退 PNG）；开启新一轮用户对话时自动剥离历史轮次 `previewFeedback` 中的图片字节（保留帧号、时间码与摘要，不影响用户上传的原始图片附件）。同一轮若模型连续发起多个 `image_propose`，进入 `_queuedImageProposals` 队列逐张确认、预览与采用（全作品写权限下采用后自动执行 `attach_asset` 落入作品素材库）。

---

## 4. 工具契约与批量编辑语义

### 4.1 共享工具与各入口专用工具

| 归属 | 工具名 | 核心输入 | 行为与安全边界 |
| --- | --- | --- | --- |
| 共享 | `source_read` | 附件引用、页码/文本范围 | 读取已登记文本剧本附件原文或图片附件元数据（受附件用途约束） |
| 共享 | `story_read` | `view=outline/detail/source/diff`、范围、分页游标、`compareRevision` | 读取幕镜树、指令明细、带行号映射的编译源码或版本差异；按需附带进入分镜时的继承状态与只读选区快照 `activeContext` |
| 共享 | `command_catalog` | `command`、`keyword`、`category`、`compact`、`includeExamples` | 无过滤时默认返回紧凑索引（约 `6.8 KB`）；指定指令或关键词时返回完整字段定义、单位、省略语义与短配方 |
| 共享 | `asset_search` | `type`、`keyword`、`includeMaterials`（默认 `true`）、`cursor`、`limit` | 统一检索作品自定义素材、已登记附件、授权导入目录与官方素材库（背景、角色立绘与差分、CG、BGM、音效），返回分页对象与 `local/cached/online/unavailable` 状态（官方 `online` 资源可直接按原键写入指令播放） |
| 共享 | `asset_preview` | `assetKey` / `assetRef`、`keyword` | 返回角色多形象与表情差分键列表、图片缩略尺寸信息或音频声学特征摘要 |
| 共享 | `asset_import` | 已登记「加入作品」附件引用、授权目录条目引用或已采用生成图引用 | 校验文件魔数、尺寸（图片 `<= 8192px`）与配额（单项 `<= 32 MiB`、作品默认 1 GiB，可在缓存设置中修改，含内嵌和暂存素材并按键去重），暂存并返回 `assetRef` |
| 共享 | `story_patch` | `baseRevision`、`requestId`、`operations`、`dryRun` | 预演或提交结构、指令与素材修改，支持 `requestId` 幂等去重，返回新版本号、稳定引用与影响范围 |
| 共享 | `story_validate` | 范围、路线 | 检查编译语法、分支标签可达性、本地与官方素材键有效性及可移植包体积 |
| 共享 | `story_preview` | `range`、`route`、`profile`、`samples`、`checks` | 固定播放参数执行离屏虚拟时钟试播，返回 `reportId`、三口径时长、轨迹摘要、演出提示与关键帧 |
| 共享 | `evidence_read` | `reportId`、时间区间、`frameId`、`commandRef`、`beatRef` | 按稳定引用或时间窗调取局部完整轨迹、单帧图片与音轨事件 |
| 共享 | `lore_search` | `scope`、`query`、`chapter`、`groupType`、`speaker`、`personId`、`lineTypes`、`sort`、`limit`、`maxHitsPerStory` | 仅在注入 `EditorLoreProvider` 时暴露；离线检索随包剧情全文索引、幕次目录与人物档案元数据（不含图片 URL），支持取消与同轮同参去重 |
| 共享 | `lore_read` | `target`（`story`/`character`）、`storyPath`/`personId`、`view`（`text`/`raw`）、锚点/分页参数 | 只读展开单篇剧情纯文本、人物档案正文与分页出场；`view=raw` 仅放行随包目录白名单 `storyPath`，按「内存 LRU → 本地缓存（不改 `playbackScope`）→ 瞬态下载（15s 总超时）」读取官方原始脚本并附带窗口前舞台基线、哈希重定位与未支持/旧版指令提醒，断网自动回退 `view=text` |
| 内置专用 | `image_propose` | `targetBeatRef`、`usage`、`prompt`、`size`、`count`、`references` | 仅在生图已配置且有写权限时暴露；`references` 仅接受受控附件、`assetRef` 或官方资源键（自动拉取瞬态缓存校验），仅创建本地提议等待用户「接受 / 拒绝」 |
| 内置专用 | `attachment_usage_propose` | `attachmentRef`、`targetUsage`、`targetBeatRef`、`reason` | 当用户忘记将上传附件勾选「加入作品」却在对话中要求放入某镜时，弹出二元确认卡请求升级用途 |

### 4.2 `story_patch` 操作集合

| 类别 | 支持的 `op` | 关键约束 |
| --- | --- | --- |
| 作品与结构 | `set_metadata`、`rename`、`insert_scene`、`insert_beat`、`move`、`duplicate`、`remove`、`set_marker` | 按父节点与 `before`/`after`/`index` 锚点定位，支持批内临时引用名，拒绝空幕/空镜与非法标记色 |
| 指令编排 | `insert_commands`、`update_args`、`replace_command`、`replace_raw` | `insert_commands` 支持从同镜 `before`/`after` 锚点自动推断 `beatRef`，拒绝退化为 `rawOnly` 的裸字符串指令（须显式传 `{raw: "..."}`）；`update_args` 支持 `unset` 移除参数 |
| 剧本与对白 | `import_script`、`insert_dialogues` | 复用 `EditorProject.fromScript` 拆镜或批量插入结构化对白 |
| 素材绑定 | `attach_asset`、`replace_asset`、`rename_asset` | `attach_asset` 自动按探测魔数补齐显示名扩展名并按字节 SHA-256 去重；`replace_asset` 按类型与作用范围替换引用 |

---

## 5. 离屏试播与三层演出校验

试播服务通过 `PreviewStagePreparer` 复用编辑器 `EditorPreviewResources` 与懒加载 `StageBundleResources` 渲染 `960×540` 真实纹理画面（`12s` 超时保护；无可见资源引用或缺纹理时跳过截图并置 `framesRenderedWithAssets: false`，避免输出全黑假帧误导模型反复排查）。报告同时提供三种时长口径：快扫执行耗时 `autoSweepMs`、显式阻塞等待累计 `fixedDelayMs` 与预计阅读时长 `estimatedReadingSeconds`。默认取帧覆盖非空 `subtitle`（紧跟 `delay` 时取中点）以及背景/插图 `fadetime` 结束后的稳态画面；长轨迹采用头尾保留截断并指引通过 `evidence_read` 按需调阅。

依据对 42 份官方主线、活动、故事集与干员密录脚本的抽样归纳，交付校验分为三个层次（配套规则已写入 [`builtin_story_editing_prompt.dart`](../lib/story_editor/agent/builtin_story_editing_prompt.dart)）：

1. **交付阻断（可证明的硬故障）**：仅编译失败、必需本地资源确定缺失、必要分支目标不可达、无法推进的死循环，以及违背用户明确可测要求时阻断交付。无纹理降级、未覆盖的次要分支或导入脚本原有的未知兼容指令均如实披露验证边界，不强迫模型改写原稿或无意义重跑试播。
2. **非阻断演出事实提示（`warning`）**：
   - `SUBTITLE_OVERLAPS_DIALOGUE`：复用 `StageFramePainter.subtitleIntersectsDialogue` 离屏排版检测舞台字幕与底部对白框同时可见且区域相交（若作者有意制作时间地点牌或双语叠层，助手可核实后保留）。
   - `SPEAKER_FOCUS_MISMATCH`：在场可见立绘 `>= 2`、非全亮/全暗、无全屏遮罩且能通过 `EditorMaterialIndex` 唯一解析说话人时，提示当前高亮槽位与说话人不一致（反应镜头或画外音可按创作意图保留）。
3. **任务导向剧情自检**：由助手结合逐镜舞台出入口状态、台词与用户意图核对改编保真度、时空连续性、分支汇合点继承状态及结尾落点；单场静默、硬切、黑幕对白、无立绘段落与片尾 BGM 延续均为合法演出手法，不套用机械模板填充镜头。

---

## 6. 当前落地状态与验证基线（截至 `e0a794e`，第四轮合入复审 · MCP 重实现）

- **静态分析与测试基线（2026-12-30，Windows x64 实测，截至 `e0a794e`）**：
  - 全仓 `flutter analyze`：**0 问题**。
  - 全量 `flutter test`（含 story_player / story_editor / app 全部目录）：**1169 通过 / 3 跳过 / 0 失败**（`8ffee2b` 测试套件整合使计数较第三轮 1277 下降，MCP 重实现新增约 3 千行测试；首跑在并行子代理负载下出现 1 例时序失败、未捕获名称，复跑全绿，与 12-28 记录的播放进度条 flaky 特征一致）。
  - 桌面 MCP 已重实现（`1dfa2ca` 共享工具层抽取 → `8e9226d` 本机 Streamable HTTP 服务端与鉴权引擎 → `91458d3` 配置模型 / 令牌存储 / 设置 UI → `a39a2d2` 宿主控制器与编辑器 / 应用壳集成 → `e0a794e` 鉴权 / 会话安全加固）：`lib/story_editor/mcp/` 重建，与内置助手共用 `lib/story_editor/tools/` 单一注册表与执行器；旧 `tool/arkarchive_mcp/` CLI 与打包遗留保持清除，无 stdio 二进制随包分发。
- **第四轮审查范围**：`1dfa2ca^..e0a794e`（5 个提交、33 文件、约 1.3 万行新增）。中间提交（`cd556a7`/`a3bfa69` lore 工具、`b3ec450`/`b8a86e3`/`08eee0a` 后台会话池与状态条、`4ecc326` 撤销 / 音频预览 / 导入路径加固、`8ffee2b` 测试整合）本轮未单独深审，仅核验其与 MCP 的交互路径；第三轮遗留 #20/#22 已确认修复（`4a13a36`/`dee4246`），#21 仍开放。
- **`e86c911` 之后新增内容（第三轮复审范围）**：`35b9e2d` 素材归属/共用键/NPC 归并、`2b4d8dc` `story_patch` 必填 `baseRevision` 并删除约束清单特性、`5c13762` 按作品多会话历史与弹窗恢复续聊、`350ef51` 同作品并行对话限制与自定义素材上限、`d98098a` 连续静默迭代进度提示、`a41e621` README 同步。新功能核心安全路径（写前钩子、baseRevision 冲突、orphan toolCalls 清洗、Key 隔离、单一真源）在恢复续聊场景均未被绕过；新发现 3 项 P1 见 7.2。
- **CI 与打包基线**：`.github/workflows/build.yml` 已补充 `check` 门禁（`pull_request` / `push main` / `tags` 触发，执行 `flutter analyze` 与 `flutter test`），全部平台构建与发布任务均依赖 `check` 通过；`lipo` 与 AppImage MCP 探测遗留已随 `d790fb5` 清除。建议为 `check` job 补 `timeout-minutes`。
- **尚未实机覆盖的平台边界**：macOS Universal 实机签名与运行、Linux `.deb` / `.tar.gz` / `AppImage` 实机接入、Android 真机多选附件与后台恢复、桌面端外链拉起浏览器尚未在对应硬件环境执行端到端冒烟。

---

## 7. 代码审查结果与待修复清单（2026-12-30，第四轮复审更新至 `e0a794e`）

本节为对 `feat/story-editor-agent` 分支的历轮全量审查与逐批收口记录（第一轮见 2026-12-25 `d3e16c1`，历史详情见 `104a87c`；第二轮至 `e86c911`）。截至 `e86c911`，7.1 的全部 P0 阻断与 5 项复审遗留、AI 设置交互与生图卡片缺陷、核心 P2 体验缺陷及 CI 测试门禁均已修复并经第三轮逐项核验确认；`assetSearch` 立绘过滤经复核为误报。**第三轮对新增功能与备份 GC 的深审新发现 3 项 P1（见 7.2 末尾），合入前建议先修复**；其余剩余项均为非阻断的稳定性加固（第二批）与架构/文档整理（第三批）。**第四轮（2026-12-30）对 MCP 重实现（`1dfa2ca^..e0a794e`）深审新发现 6 项 P1（#24~#29，见 7.2 末尾），建议合入前修复**；第三轮 #20/#22 已确认修复，#21 仍开放。

### 7.1 P0 合入阻断与复审遗留（截至 `e86c911` 全部清零）

> **修复状态（2026-12-28，全量 `flutter analyze` 0 问题、`flutter test` 1220 通过）**：
> - **P0#1 & P0#2** 已修复（`0b4347d`、`ddf51ba`）：`EditorWorkspaceService.open()` 始终以传入的最新作品为唯一真源，不再恢复旧 `workingProjectJson`；补丁提交前通过 `onBeforePatchApply` 先同步未失焦编辑，移除落盘后的 `_commitPendingEdits()`。
> - **P0#3** 已决策全量移除（`d790fb5`）：删除未接线的桌面 MCP 模块、CLI 工具、打包步骤、配置与测试（同步作废 7.2 #16~#18）；历史实现保留在 git 历史中。桌面 MCP 已于 2026-12-30 以应用内本机 HTTP 形态重实现（`8e9226d`~`e0a794e`，无 CLI / 打包遗留），审查结论见 7.2 第四轮。
> - **P0#4** 已修复（`f2fc3b3`、`ddf51ba`）：`StoryEngine.advance()` 增加推进步数上限与 `_playbackTrace` 上限；`StoryPreviewService` 拆分 `warpLoopDetected` 与 `traceLimitReached`。
> - **P0#5（设置页 `PageStorageKey` 回归）** 已修复（`d790fb5`）：根设置页恢复为 `settings-root`，`product_ui_test` 全绿。
> - **第一波复审新发现的 5 项遗留全部修复（`88265f0`、`e3b418f`）**：
>   1. ~~P1 死循环中止后「跳过节点」逃生通道失效~~：已于 `_resetAfterSkip()` 与 `restore()` 补齐 `_advanceLoopAborted = false`（`88265f0`）。
>   2. ~~P1 `bindProject` 异步加载窗口手改覆盖~~：`EditorAgentBridge` 在绑定窗口内缓存最新手改，加载完成后按代际对账并 `syncExternalProject` 补齐（`e3b418f`）。
>   3. ~~P2 大循环体死循环降级为 warning~~：达到 `trace` 上限后仅停止追加轨迹，保留 `warp` 重入计数与引擎推进直至判定死循环（`88265f0`）。
>   4. ~~P2 熔断早退致 `activeBeat!` 空断言~~：`onReturn` / `onDialogue` 补齐判空保护（`88265f0`）。
>   5. ~~P2 防回归测试缺口~~：补齐手工注入旧 `workingProjectJson` 忽略测试、大循环体死循环与超长合法剧本不误报单测（`88265f0`）。

### 7.2 P1 高危问题收口进度

**备份与 AI 设置（全部清零）**

1. ~~**老用户 `includeSettings` 静默升级为含 Key 配置备份**~~ **已修复（`b5769e3`、`e86c911`）**：含 API Key 备份（cc-switch 风格）为预期产品设计，已在界面明确注明「未加密明文存储于远端」；旧版 `includeSettings` 不再静默映射为 `includeConfig: true`，缺少新字段时默认 `false` 由老用户升级后手动勾选。
2. ~~**合并恢复破坏「Key 绑定 URL」不变量**~~ **已修复（`00a057d`）**：合并恢复对话供应商时若同 ID 且归一化 URL 变化、远端 Key 为空，自动删除本地旧 Key（与生图分支对齐）；MCP 开关已随 `d790fb5` 删除。
3. ~~**图片服务地址逐键保存删 Key 且设置页保存按钮冗余**~~ **已修复（`00a057d`、`e86c911`）**：生图配置改为本地草稿，编辑 URL/模型/高级参数不再逐键落盘删 Key，收敛为单个底部「保存配置」按钮并在 URL 变更清 Key 后即时刷新 `_imageKeyConfigured` 与警告提示；对话供应商编辑弹窗同步移除思考预算/最大输出/上下文上限 3 个独立「应用」按钮，统一在底部保存时校验落盘；清理死代码 `_handleAiTestAndSave` / `onTestAndSave`。
4. ~~**新备份清单缺失 `contentAddressedObjects` 且远端旧密钥对象滞留**~~ **已修复（`b5769e3`）**：`BackupManifest.toJson` 补回 `'contentAddressedObjects': true` 兼容 v1.5.0；为 WebDAV（`PROPFIND`）与 S3（`ListObjectsV2`）补齐 `list()`，每次提交新清单后自动清理未被 `manifest.json` 引用的远端旧 `objects/` 与 `blobs/`（列举受限时按旧清单差集兜底，清理异常不回滚成功备份）。

**共享内核**

5. ~~**`assetSearch` 的 `type=character/image` 过滤把官方立绘全部滤掉**~~ **复核为误报（不成立）**：`kindMatches` 仅过滤本地素材源，官方素材循环走独立的 `categories` 映射（`character` → `['character']`，`image` → `['background', 'character', 'cg']`），官方立绘检索正常。
6. ~~**`open()` 恢复引用表失败时静默回退为基线编号**~~ **已修复（`0b4347d`、`ddf51ba`）**。
7. **待修（第二批）｜共享内核复合项（上一轮 P1#4 / P1#5 / P1#10）**：`syncExternalProject` 仅比数量不比内容（引用漂移）；`applyPatch` 先改内存再落盘、`FileAgentSessionStore` 固定 `.tmp` 且 `read()` 未捕获 `TypeError`；`replace_asset` 漏 `character.name2` 且继承作用域未补覆盖指令；`assetPreview` 音频预览未接 `AudioFeatureExtractor`。

**内置 Agent 运行时**

8. **待修（第二批）｜无进展熔断缺失与评估超时为 `0`**：重复同参只读调用与连续 `story_patch` 参数报错无早停熔断；`eval_config.dart` 的 `caseTimeoutSeconds=0` 允许永不超时。
9. **待修（第二批）｜用户附件图片未纳入瘦身体系**：用户参考图未缩放压缩、内存双拷贝且每轮请求全量重发，token 估算按固定 `1000` 失真。
10. ~~**生图队列失联与确认卡片 6 项缺陷**~~ **已修复（`e3b418f`、`e86c911`）**：取消/认证失败/未知计费分支推进 `_queuedImageProposals`；`cancelled`/`rejected`/`expired` 终态卡片提供「关闭」按钮（直接收起并推进队列，不重复发放弃消息或触发新轮模型请求）；缺 Key 确认返回失败结果并解除按钮 loading 锁；`failed`/`completed` 态重新编辑/重新生成可重建 `pending` 提议；下载重试加防重入锁与 loading；`onMattingApplied` 接线至 `applyMattingToActiveImage`，采用时落入去底透明 PNG。
11. **待修（第二批）｜清空对话写盘竞态与 `command_catalog` 批量查询无上限**：`clearConversation` 与在途 `_persistMessage` 需加串行/代际防护；`command_catalog` 的 `commands` 参数与 `unknownCommands` 需加上限。

**生图与素材**

12. **待修（第二批）｜下载安全 5 项与响应体 `toBytes()` 无上限**：DNS 解析后 IP 校验、`url.userInfo` 拦截、流式总超时、非 2xx `drain` 超时、`b64_json` 解码前长度预检，以及生图响应 `toBytes()` 改为有界读取（原审查第 ③ 项 IPv6 `fc00::/7` 掩码 `(v6[0] & 0xfe00) == 0xfc00` 复核正确，不成立）。
13. **待修（第三批）｜离线打标 `--apply` 覆盖已有人工 `summary`/`tags`**：[`tool/editor_materials/tagger.dart:478-527`](../tool/editor_materials/tagger.dart#L478-L527) 在 `!overwriteCurated` 时应优先保留非空已有标注。

**试播与播放引擎**

14. ~~**播放内核反向依赖编辑器模块**~~ **已修复（2026-12-29）**：`StoryEngineObserver` 已移至 `lib/story_player/runtime/story_engine_observer.dart`，`aiSettingsRecordUri` 与清空缓存保留集合归 `lib/story_player/data/asset_store.dart`，`lib/story_player/` 不再导入 `lib/story_editor/`；观察者契约测试现已并入 `test/story_player/runtime/engine_test.dart`。
15. **待修（第二/三批）｜`autoSweepMs` 与 `totalDurationMs` 同值及 `_reports` 无界增长**：[`story_preview_service.dart:927-929`](../lib/story_editor/preview_runner/story_preview_service.dart#L927-L929) 与 `:1217` 需统一口径并为 `_reports` 增加容量上限。

**MCP 与打包 CI（全部清零 / 作废）**

16. ~~**MCP 宿主与 CLI 协议问题**~~ **已随 `d790fb5` 全量移除 MCP 而作废**。
17. ~~**MCP 全局图片外发开关与版本协商**~~ **已随 `d790fb5` 全量移除 MCP 而作废**。
18. ~~**Linux AppImage `/opt/...` 硬编码与 macOS `lipo` 后未 `codesign`**~~ **已随 `d790fb5` 移除 `arkarchive-mcp` 打包逻辑而自动失效**（旧文档中的残留说明已于 2026-12-29 清理）。
19. ~~**CI 无静态分析与测试门禁**~~ **已修复（`88265f0`）**：`.github/workflows/build.yml` 已增加 `check` job 跑 `flutter analyze` 与 `flutter test`，所有构建与发布任务依赖 `check` 通过。

**第三轮复审新发现（2026-12-29，HEAD `a41e621`，新增功能与 GC 深审，合入前建议修复）**

20. ~~**P1｜WebDAV GC 可把集合误判为文件并递归删除活备份**~~ **已修复（`4a13a36`）**：`list()` 改为同时解析 `<resourcetype><collection/>` 与尾斜杠，Depth:1 逐层展开（最深 4 层、并发 4）覆盖两层深 `objects/xx/sha`；GC 仅删除通过 `BackupRemotePaths.isValidContentAddressedPath` sha 布局校验的路径（`backup_service.dart:1341,1352`），集合与非本应用文件不再命中；`backup_gc_test.dart` 新增 211 行回归（含无尾斜杠集合情形）。
21. **P1｜GC 多设备竞态无保留期**：[`backup_service.dart:1334-1362`](../lib/app/backup/backup_service.dart#L1334-L1362) 删除一切不被「本机刚提交清单」引用的对象，包括他机更新清单引用的对象与他机已上传未提交清单的对象；旧快照零保留期立即删。manifest 本是 last-writer-wins，GC 把「旧对象仍在可恢复」的覆盖竞态升级为不可逆物理删除。修复方向：旧快照对象加保留宽限期，或引入条件写/设备租约。另：他机持旧清单恢复中途对象被删会失败（阶段一全量校验后才写本地，不会半恢复，属可用性问题）。**第四轮核验（2026-12-30）：`4a13a36` 仅补 sha 布局路径校验，保留宽限期仍未实现，本项继续开放。**
22. ~~**P1｜作品级会话索引 decode 未捕获 TypeError，类型损坏致助手永久绑定失败**~~ **已修复（`dee4246`）**：decode 补 `on TypeError` 回退空数据，四处裸 `as List?` 改为类型安全 `_asList`，`bindProject` 对 `open()` 补兜底（bridge 重构 +215/-96），新增类型损坏与绑定容错测试（`agent_session_store_test.dart` +36、`editor_agent_integration_test.dart` +43）。
23. **记录｜明文密钥备份为知情 opt-in 产品决策，残余风险在案**：含 API Key 备份（cc-switch 风格）已确认为预期产品设计，默认关闭、开关副标题与恢复弹窗均明示「未加密明文存储于远端」。残余边界：远端 Key 非空时无条件写入并绑定远端 profile（`ai_settings.dart:2292,2305-2306`），若远端快照本身被篡改（baseUrl 改写、Key 保留），恢复仍会把旧 Key 绑到攻击者 URL；快照格式无 Key↔URL 绑定记录，客户端无法区分「他机合法改址」与「篡改」。另 S3 错误响应体仍完全不解析（仅状态码映射）、实体解码先 `&amp;` 后其余存在双重解码顺序缺陷（对 hex-sha 键无实害）。

**第四轮复审新发现（2026-12-30，HEAD `e0a794e`，MCP 重实现深审，合入前建议修复）**

24. ~~**P1｜initialize 不做版本协商，恒返 2025-11-25，违反规范 MUST**~~ **已修复（`be517bd`）**：`_handleInitialize` 按 `kMcpSupportedProtocolVersions` 原样回显客户端请求的受支持版本（`2025-03-26` / `2025-06-18` / `2025-11-25`），否则回退 `kMcpProtocolVersion`，并记录至会话与 `story_status`；`mcp_http_server_test.dart` 已修正弱断言并补全版本回显与未知版本回退测试。
25. ~~**P1｜控制器配置读-改-写竞态，撤权 / 只读降级可被静默回滚**~~ **已修复（`d2aafdd`、`ef9bd76`）**：`AiSettingsRepository` 新增串行锁内原子 `updateMcpConfig`，控制器全部配置修改方法均改为原子 updater 并以最新 `config` 驱动状态同步；同步按产品决策精简 MCP 配置（去 Bearer Token / 行为开关 / 只读二级按钮，保留按作品开关与导入目录白名单、端口默认折叠，顶栏改为无文字紧凑图标按钮）；补充 `ai_settings_test.dart` 与 `mcp_editor_integration_test.dart` 并发原子更新回归测试。
26. ~~**P1｜软删除写盘窗口，在途 MCP 后台补丁可覆盖删除标记（作品复活）**~~ **已修复（`ef9bd76`）**：`EditorMcpHostController` 新增 `prepareForProjectDeletion` / `cancelProjectDeletion` 与按作品串行化的 `_backgroundWrites` 队列，落盘前复核代际、删除态与授权；软删除、彻底删除及 30 天过期清理均改为先中止 MCP 在途请求并等待后台落盘完成后再删/写盘，补回归测试。
27. ~~**P1｜owned 工作区异步打开窗口内已提交手改丢失，可被 MCP 旧基线补丁覆盖**~~ **已修复（`ef9bd76`）**：`EditorMcpHostController` 新增 `_pendingManualProjects` 暂存与 `_openingWorkspaces` 并发复用，owned 工作区打开完成后与最新 live / pending 手改对账并推进 revision，旧基线补丁稳定命中 `REVISION_CONFLICT`，补回归测试。
28. ~~**P1｜备份恢复不取消在途 MCP 写入、不作废旧工作区写租约**~~ **已修复（`ef9bd76`）**：`McpHttpServer` 新增 `cancelAllInflight` / `cancelInflightForProject`，`EditorMcpHostController` 新增 `prepareForExternalReload` 并在 `BackupSettingsPanel.onBeforeRestore` 中于恢复写盘前中止在途 MCP 请求、作废旧写租约并等待后台落盘结束；`isActive` / `isWriteLeaseValid` / `_persistAndNotifyPatch` 与 `_openOwnedWorkspace` 均纳入 `_generation` 代际与 `leaseToken` 校验，补回归测试。
29. ~~**P1｜MCP 路径回合缓存永不重置，素材预览与 lore 去重跨请求 / 跨客户端永久生效**~~ **已修复（`be517bd`、`ef9bd76`）**：`StoryEditorToolExecutor` 新增 `enableTurnDedupe`（内置助手默认 `true`，MCP 托管执行器显式传 `false`），彻底消除跨请求/跨客户端误屏蔽；补充 `story_editor_tools_test.dart` 与 `mcp_editor_integration_test.dart` 回归测试。

**第四轮 P2（分组，归入第二 / 三批）**：

- **服务器层**：无会话 / SSE 连接数上限与空闲回收（`lastActivityAt` 被记录但无消费者，已吊销会话永不清理）；请求体读取无超时（8MiB 上限只防大 payload 不防慢滴灌）；POST 不校验 Content-Type/Accept；内部异常原文回传客户端（`'Internal error: $error'`，可能含本地路径）；`dispose()` 不吊销会话 / 不释放租约（依赖调用方先 stop，当前唯一调用点为应用退出）；`tools/list_changed` 向同会话所有 SSE 流广播（违反单流投递 MUST NOT）；404/405/403 在鉴权之前返回（可未授权探测端点，信息量极小）；鉴权失败无限流 / 锁定（256-bit + 回环下属纵深防御缺口）。
- **鉴权与设置**：作品撤权后在途读请求不被取消（写被租约复核拦截，读会跑完返回内容）；客户端配置 JSON 明文展示完整 Bearer token（令牌行遮蔽形同虚设，无明文风险提示）；重置令牌一键无确认（立即断开所有外部客户端）；`includeConfig` 明文备份携带 MCP 元数据（authorizedProjects 作品 ID + 可写标志、allowedImportDirs 本机路径；令牌不在其中，恢复侧 overwrite/merge 均保留本机 mcp）；`writeRevoked`（停止并接管）不持久化，重启后恢复直接可写，且「重新授权作品」提示对会话级接管有误导；多开实例共享令牌 / 配置无跨实例互斥（固定端口第二实例 error 态，port=0 可双跑互相覆盖）；`McpClientSession.toJson`/`McpProjectGrant.toJson` 全量版含 lease 凭证当前无调用方（潜在误用面）。
- **宿主与集成**：两个 MCP 会话可互相静默抢占写租约（dryRun 也抢占，无 WRITER_BUSY，所有权乒乓致对方 story_undo 失败）；彻底删除先删文件后吊销 MCP（条件性，需授权残留）；已 mutate 的迟到写入被取消后工作区内存与磁盘 diverge，「被丢弃」内容可随后续补丁复活；requestId 重放返回当前项目 + 旧 revision 且重复触发 onPatchCommitted 产生幻影撤销步；控制器配置类 async 方法无异常兜底（UI 全 unawaited，磁盘失败穿透 zone）；快照恢复（`_onAgentSnapshotRestored`）不同步 MCP 托管工作区；手动同步不标记试播报告 stale（evidence_read 旧报告返回 stale=false，MCP 无内置侧交付前 revision 比对兜底）；MCP 不受会话池并发上限 3 约束，托管工作区 / 标题缓存无上限；同一作品短暂存在双工作区实例（owned + bridge 各持写者与独立 revision，是 #27/#28 的结构性根源）。
- **共享工具层**：executor 不按调用方身份过滤工具名（MCP 可按名调用未暴露的 source_read，当前被空附件授权拦截，不变量依赖下游权限兜底）；executor filePath 导入分支无界读文件（MCP 服务器路径当前不可达，走宿主有界读取，属潜在风险）；evidence_read 轨迹切片无条数上限 / 分页（既有行为，非重构回归）。
- **文档同步**：计划文档 §4.1 lore_search/lore_read 归属「内置专用」与实现及 `story-editor.md:46`（MCP 随 loreProvider 注入暴露）不一致，本轮已修正为共享；§3 模块表已补 tools/ 与 mcp/ 行。

**第四轮已核实良好（无需重复审查）**：仅绑定 loopbackIPv4 + `shared:false`；Host 仅允许 127.0.0.1/localhost 且端口匹配 boundPort，Origin 仅允许 http 回环（拒 userInfo/query/fragment/非根路径），防 DNS rebinding；Bearer sha256 双摘要 + 定长 XOR 常数时间比较；令牌 32 字节 Random.secure → 43 字符 base64url，flutter_secure_storage 独立键 `story_editor_mcp_token_v1`，不进设置 JSON / 备份 / 导出 / 日志 / URL；会话 id 24 字节随机、服务端不接受客户端自带 ID；令牌轮换代际++ 吊销全部会话 + 关 SSE + 取消在途；story_status 用 toPublicJson、story_open 剥离 leaseToken/workspaceSessionId（有测试）；image_propose/attachment_usage_propose 服务器黑名单 + executor 无分支双重阻断；导入白名单真实路径解析 + 严格前缀边界 + 符号链接 / junction 逃逸防护 + 有界读取防 TOCTOU；共享工具层重构行为等价（story_patch/asset_import/source_read/story_preview/lore 等逐工具对照旧实现，无丢失 / 弱化校验，多处反而加固）；baseRevision 必填 / REVISION_CONFLICT / requestId 幂等 / 写租约代际作废 / 统一撤销栈（source: mcp）/ onBeforePatchApply 写前提交在 MCP 路径完整保留；备份恢复 overwrite/merge 双路径保留本机 mcp 配置与令牌；新 UI 全部 Ak* 合规；`e0a794e` 九项加固（常数时间比较、Host 端口校验、协议版本头校验、重复 id 取消、轮换代际吊销、lease 脱敏、切作品释放旧租约、syncProjectGrant 保留 writeRevoked、导入有界读取 / undo 租约校验 / 只读不覆盖写绑定）全部落地。

**第四轮测试缺口**：`mcp_http_server_test.dart` 对 JSON-RPC 错误族（-32700/-32600/-32601）、非法 UTF-8、chunked 超限、GET SSE/DELETE 鉴权、Host 错端口、MCP-Protocol-Version 400、重复 id 零测试；版本协商弱断言（:707-710 恒真）与 :852 `isA<List>()` 恒真；`mcp_editor_integration_test.dart` `workspaceForProject: (_) => null` 使核心契约「与内置助手共享同一工作区」的集成路径完全未测，无并发（双客户端同作品 / 在途接管撤权轮换）、生命周期（删除 / 恢复 / detach / setPort / setEnabled 打断）、后台落盘分支用例；MCP source_read 按名调用拒绝、evidence_read includeImage 门控、回合缓存跨请求持久化、requestId 重放均无直接测试。补测优先级：版本协商回显 > 生命周期 / 并发 > JSON-RPC 错误族 > 共享工作区集成 > e0a794e 三项无测试加固。

### 7.3 P2 边界问题收口进度

- **本轮新增已修复（`88265f0`、`00a057d`、`e3b418f`、`e86c911`）**：
  - 指令目录 5 处默认值与播放引擎对齐（`delay.time=0`、`playmusic.crossfade=0.4`、`backgroundtween`/`imagetween.duration=0`、`focusout.duration=0`、`cameraeffect.keep=false`）；
  - `AgentChatPanel` 将输入法 `composing` 判断前置至 `Shift+Enter` 之前，保护中文拼音候选框；
  - `AgentMarkdown` 接线 `onLinkTap` 白名单外链（仅 `http`/`https` 且非空 `host`）；
  - `_history` 在 `redo` 执行前同样先停止运行中的助手；
  - `sprite_matting` 边缘采样优化为四边 `O(W+H)`，`SpriteMattingDialog` 滑块重算增加 120ms 防抖并在点击「采用去底结果」时即时刷清未落盘防抖结果；
  - 删除死代码 `_handleAiTestAndSave` / `AiSettingsPanel.onTestAndSave`；
  - `tagger.dart` 已使用 `${target.path}.tmp.$pid`，固定临时文件问题已不存在。
  - 清理过时 MCP 发行/已删能力说明、重复 Windows 说明，并补充编辑器维护入口（2026-12-29）；
- **剩余待修 P2（归入第二/三批）**：`EditorWorkspaceService._snapshots` 淘汰条件 `if (oldest != 0)` 恒假及 `requestRecords`/`_batches` 无上限；官方素材目录缺 `fx` 分类与 `_resolveOfficialAsset` 缺 `cutin` 分支；`SessionPermission.allowsImportPath` 未防 `..` 与 Windows 盘符大小写；`/images/edits` 未设 `contentType` 与 `stripImageMetadata` 未清 WebP / JPEG EXIF 转正。
- **第三轮新增 P2（2026-12-29，新功能审查）**：
  - 会话 v1→v2 无迁移，旧单会话历史静默丢弃（v1 从未发布，仅影响跟踪特性分支的设备，建议合入说明明示或做一次性迁移）；
  - 对话体积无上限且每条消息全量重写文件（附件 base64 永久落盘，长运行 I/O O(n²)，单作品可达数百 MiB；试播帧已有瘦身，附件图未纳入）；
  - 跨版本续聊仅软提示，系统提示词暴露当前版本号，模型理论上可跳过 `story_read` 用当前 revision 提交基于旧内容理解的补丁（建议恢复陈旧对话后首轮注入请求级硬提示）；
  - 重命名缺失明细文件的非活跃对话留幽灵索引（切换时才清理）；
  - 桌面多开无跨进程互斥，同作品索引/明细 last-write-wins（进程内单实例架构已保证，建议文档注明限制或加目录锁）；
  - 备份恢复超限草稿后、重新 `list()` 前的保存会被配额误拒（`writeRawDraft` 清 previous 所致，窗口窄）；
  - 静默提示达阈值后每次请求重复注入（约百 token/请求）、计数不跨恢复持久化（设计取舍，记录在案）；
  - `story_patch` 缺 `baseRevision` 的拒绝分支无直接单测（现有用例被更早的 NOT_AUTHORIZED/暂停分支拦截）；
  - NPC `mergeInto` 语义正确性依赖人工核实（代码只防指向冲突，本轮已撤销「安东尼奥」同名异人反向映射，建议维护文档保留复核清单）。

### 7.4 合入结论与后续批次（第四轮复审，截至 `e0a794e`，2026-12-30）

**状态：需修复后合入。** 验证基线全绿（analyze 0 问题、1169 通过 / 3 跳过 / 0 失败）；MCP 重实现的安全底座（回环绑定、Host/Origin 防 DNS rebinding、256-bit Random.secure 令牌 + secure storage 独立键、sha256 常数时间比较、令牌不进备份 / 导出 / 日志 / URL、lease 凭证对外剥离、image_propose/attachment_usage_propose 双重阻断、导入白名单防符号链接 / junction 逃逸 + 有界读取）与共享工具层重构等价性（baseRevision/requestId/写租约 / 统一撤销栈不变量完整保留）经逐项核验确认有效，`e0a794e` 九项加固全部落地；第三轮 #20/#22 已确认修复，#21 仍开放。但第四轮深审新发现 **6 项 P1（#24~#29）**：版本协商违反规范 MUST 影响外部客户端接入、配置竞态可静默回滚撤权、三处生命周期竞态（软删除 / owned 打开窗口 / 备份恢复）可致数据丢失或作品复活、MCP 回合缓存永不重置致核心工作流降级，**建议合入前先修复**（预估 2~3 天）：

1. **合入前（第四波，约 2~3 天）**：#24 initialize 回显请求版本（支持列表内）并修正弱断言；#25 配置 read-modify-write 移入仓库串行段（mutator API）；#26/#28 删除 / 恢复写盘前先中止在途 MCP 请求并 takeover 旧租约，后台落盘纳入串行队列；#27 owned 工作区 open 完成后对账最新 live 项目；#29 按 MCP 请求 / 会话重置回合去重表。顺带修 #21 GC 保留宽限期，补 JSON-RPC 错误族 / GET/DELETE 鉴权 / 共享工作区集成测试与 baseRevision 缺失拒绝单测、`check` job 超时。
2. **第二批（稳定性与安全加固，可合入后）**：Agent 无进展熔断（#8）、用户附图瘦身（#9）、清空对话写盘竞态与 `command_catalog` 上限（#11）、生图下载安全 5 项与 `toBytes()` 上限（#12）及 `/images/edits` `contentType` / EXIF 转正、共享内核 #7a~f 与 `_snapshots`/`_batches`/`requestRecords`/`_reports` 容量上限、会话体积上限与跨版本续聊硬提示。
3. **第三批**：`autoSweepMs` 口径整理（#15）、离线打标保留人工标注（#13）、跨进程互斥说明、v1 会话迁移说明。

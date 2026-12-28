# 剧情编辑器 AI 创作方案与代码审查清单：内置对话 Agent 与桌面 MCP 服务

本文定义「方舟档案室」剧情编辑器的两套 AI 创作架构、工具与安全契约、离屏试播校验标准，以及基于 `feat/story-editor-agent` 分支（提交 `d3e16c1`，2026-12-25）的代码审查结果与待修复项。手动编辑、试播和打开已保存作品不依赖任何模型服务或模型上下文协议（MCP）；两个 AI 入口默认关闭，可独立启用。

| 入口 | 目标平台 | 用户配置项 | 职责边界 |
| --- | --- | --- | --- |
| 内置剧情助手 | Windows、macOS、Linux、Android | 对话模型服务 URL 与 API Key；需要生图时独立配置生图服务 URL 与 API Key | 应用管理对话循环、实时直改当前作品、离屏试播与统一撤销栈；生图与附件用途升级须经用户在应用内二次确认 |
| 外部 Agent（MCP） | Windows、macOS、Linux | 在桌面端启用 MCP，将 `stdio` 配置写入外部客户端并在应用内授权作品 | 外部客户端管理模型、上下文与费用；桌面应用仅开放获准的作品范围、受控工具与试播证据，不暴露应用密钥 |

---

## 1. 创作流程与界面交互

### 1.1 内置剧情助手（实时直改与统一撤回）

1. **打开与自适应布局**：用户从「本地作品」新建或打开作品后展开「剧情助手」。编辑器按扣除 `216px` 全局导航栏后的可用宽度 `W` 切换四档布局，消除多栏挤压与走带条溢出：
   - `W >= 1440px`（超宽屏）：结构树、舞台与指令、属性检查器、剧情助手四栏并排，助手面板支持拖拽调宽并持久化到 `PlaybackSettings.editorAgentPanelWidth`。
   - `1040px <= W < 1440px`（常规桌面）：自动临时折叠结构树（关闭助手时恢复），右侧槽位由「属性」与「剧情助手」互斥停靠，保证中间舞台与指令区获得 `680–1080px` 宽度。
   - `700px <= W < 1040px`（中窄屏）：助手以右侧 `360px` 覆盖抽屉打开，不挤压底层工作台。
   - `W < 700px`（窄屏与移动端）：编辑视图与剧情助手整屏切换。
2. **纯净对话流与折叠活动条**：面板采用单层 `40px` 顶栏（左侧脉冲状态灯 `AkPulseDot` 与标题，右侧仅保留「约束清单」「新对话」「关闭」）。主对话流只展示纯净用户输入（隐藏内部编辑器上下文与附件 ID 尾注）、受控 Markdown 助手正文（基于 `markdown` GFM AST 与 `Ak*` 组件渲染，禁止原始 HTML 与远程图片请求）以及待确认卡片。内部工具调用与自动试播反馈统一聚合为默认折叠的「执行活动条」，支持两级展开查看中文步骤、试播缩略图与脱敏 JSON；流式生成期间按 `60ms` 节流刷新正文，底部工作横幅通过 `AkScanBar` 与实时工具名反馈进度。
3. **一体式输入区与多选附件**：底部输入区支持多选添加最多 6 个本地文件（PNG/JPEG/WebP 图片、MP3/WAV/M4A/OGG 音频、TXT/MD 剧本，单项上限 `32 MiB`），允许无文字纯附件发送。图片默认标为「理解参考」，音频默认标为「加入作品」，支持在附件芯片上切换「理解参考 / 生图参考 / 加入作品」。输入区底部提供当前模型的思考强度快捷切换器（仅开启思考且已配置候选档位时显示）以及单一双态「发送 / 停止」主按钮；桌面端支持 `Enter` 发送、`Shift+Enter` 换行（需保护中文输入法组合态）和运行中按 `Esc` 停止。
4. **二元暂停确认**：凡需暂停等待用户决策的卡片（生图请求确认、生图结果采用、附件从「理解参考」升级为「加入作品」确认），底部主操作统一收敛为 **「接受」** 与 **「拒绝」** 两个按钮。
5. **实时直改与轻量摘要**：每次 `story_patch` 成功后立即同步更新当前打开的 `EditorProject`、舞台画面与结构树高亮（温和自动跟随在用户未聚焦输入框时生效），并按「单次 `story_patch` 一步」压入编辑器左上角统一撤销栈（`Ctrl/Cmd+Z`）。首次产生 AI 写入前，应用在 `agent_temp/<projectId>/` 静默保存会话前快照（最多保留 5 份）。仅当本轮实际修改了作品时，末尾才展示可关闭的轻量「本轮变更摘要」卡（提供「播放」与一键回退同 `turnId` 连续步骤的「撤回本轮」）。

### 1.2 外部客户端通过桌面 MCP 创作

1. 用户在桌面端「系统设置 → 创作设置 → 外部 Agent（MCP）」启用本机服务，复制随包 `arkarchive-mcp` 的 `stdio` 配置到外部客户端。
2. 客户端启动 `arkarchive-mcp` 子进程并通过本机套接字握手后，用户在应用内选择作品并授权可读/可写范围、允许导入的本地目录和是否允许返回图片（`allowImageReturn`）。
3. 外部 Agent 调用受控工具读取结构、导入授权目录素材、提交 `story_patch` 并轮询 `story_preview` / `story_job` 获取执行轨迹与关键帧。用户可随时在应用内「停止并接管」，使旧会话写许可立即失效。

---

## 2. 设置、模型能力与安全边界

### 2.1 对话模型多供应商与多协议适配

- **多供应商卡片与预设（CC Switch 交互风格）**：对话模型支持维护多套 `AiChatProviderProfile` 供应商档案（支持从 `provider_presets.dart` 预设一键创建：OpenAI、OpenAI Responses、Anthropic Claude、Google Gemini、DeepSeek、OpenRouter、硅基流动、智谱 GLM、Kimi、Ollama 与自定义供应商），提供协议筛选、一键热切换、模型快切菜单、单卡独立测速/探测、复制与确认删除；剧情助手底栏同时提供紧凑的「供应商 · 模型」快捷切换器（运行中禁用，切换不清空对话历史，切至纯文本模型且草稿含图时展示提醒）。
- **四协议适配内核（`lib/story_editor/agent/protocols/`）**：复用 `dartantic_ai 3.4.2` 内置模型并结合 `GuardedAiHttpClient` 拦截器，通过 `ChatProtocolRegistry` 适配 `openaiCompletions`、`openaiResponses`、`anthropicMessages`（剥离末尾 `/v1` 防 `/v1/v1`，按 `tool_use` ID 回放签名思考块，支持剥离默认 `anthropic-beta` 与 Bearer 覆写）与 `googleGenerativeAi`（支持 `/v1beta`、`/v1`、读取 `inputTokenLimit`，互斥发送 `thinkingLevel` 与 `thinkingBudgetTokens`）。`MessageTransformer` 在跨协议或跨模型切换时自动剥离不兼容思考签名、按协议上限映射 `tool_call.id`、合并多条 `system`、补齐非连续孤立工具响应并在纯文本模型下剥离图片字节。
- **密钥隔离与串行持久化**：每个供应商 API Key 独立保存在 `story_editor_ai_chat_provider_key_v2_<sanitizedId>`（旧版配置仅在含非空旧数据时迁移为 `legacy_default` 并兼容读取 `story_editor_ai_chat_api_key_v1`）；`AiSettingsRepository` 内部串行化所有读写，修改某供应商 URL 时先解绑旧密钥再重新读取，测试并保存失败时完整回滚原配置与密钥状态（原无密钥时清理本次被拒密钥）。异常与日志脱敏覆盖明文 Key、`Bearer`、`x-api-key`、`x-goog-api-key` 与 `?key=`。
- **单模型画像（`AiModelProfile`）**：支持按协议调用模型列表弹窗批量导入（自动预填服务声明的 `inputTokenLimit`），每模型独立保存 `supportsVision`（默认 `true`）、`supportsThinking`、自定义 `reasoningEfforts` / `reasoningEffort`、`thinkingBudgetTokens`、`maxOutputTokens` 与 `contextWindowTokens`（默认 `256K`，按 `85%` 触发历史压缩）。
- **连接诊断**：单卡「测试连接」与弹窗「测试并保存」依次校验鉴权、无副作用工具调用往返与合成图视觉识别，记录带 `protocol` 的 `ModelCapabilityCache` 与 `lastLatencyMs`；失败不覆盖原可用配置。

### 2.2 图片生成服务（可选）

- **独立凭据与双接口适配**：生图 API 根地址与密钥（`story_editor_ai_image_api_key_v1`）与对话服务完全隔离，同域名也不自动共用。无参考图调用 `POST /images/generations`（JSON）；带参考图调用 `POST /images/edits`（`multipart/form-data`，单图字段名为 `image`，多图统一为 `image[]`，发送前校验格式并清理图片元数据）。
- **高级兼容策略**：提供默认收起的「高级参数」（是否支持 `/images/edits`、`sendResponseFormat` 三态控制并对 `gpt-image-*` 默认省略 `response_format`、是否支持透明背景 `background: "transparent"`）。生图失败**不做自动重试**，将 HTTP 状态码与脱敏错误返回给对话模型判断，任何新请求必须重新经用户二次确认。
- **响应解析与安全下载**：逐项解析 `data[]`，优先读取非空 `b64_json`（兼容去除 `data:` 前缀），为空时回退读取 `url`。下载外部 `url` 时默认拒绝内网、回环和云元数据地址，限制单图 `32 MiB` 与超时，禁用自动重定向并手动校验每跳地址（最多 5 跳，`401/403` 带 `Location` 直接报错）：仅与已配置生图端点完全同源时允许沿用端点协议策略并携带 Bearer 密钥；一旦发生跨源跳转，永久剥离后续各跳的 Bearer 令牌。
- **边缘连通纯色去底**：针对立绘/道具生成图，检测四角与边缘像素；若为非透明纯色底，提供基于四连通边缘泛洪与羽化的本地去底预览，保护角色主体内部的白色细节。

### 2.3 平台差异、局域网放行与会话存储

- **HTTPS 默认与局域网明文开关**：默认要求 HTTPS；对话与生图设置各自提供显式开启的本地/局域网 `http://` 放行开关（仅限回环与私网地址，展示明文传输风险警告，严禁明文 HTTP 访问公网或云元数据地址）。`GuardedAiHttpClient` 对对话请求强制校验同源并拒绝任何重定向。
- **作品级会话存储**：非敏感 AI 设置保存在 `aiSettingsRecordUri`（`https://local.invalid/story-editor-ai-settings-v1`，清空媒体缓存时保留）。每个作品的对话历史、原句索引、约束、`requestId` 幂等记录、「结果未知，可能已计费」记录、待处理候选和压缩快照独立保存在 `story-editor-v1/agent_sessions/<projectId>.json` 与 `agent_temp/<projectId>/`，不计入 `96 MiB` 作品资源上限，不进入远程备份或导出作品包；随作品 30 天回收站保留，彻底删除作品时一并清除。

---

## 3. 核心架构与模块职责

```text
手动编辑 (_change) ─────────┐
内置对话 ↔ Dartantic 适配层 ─┼─▶ 权限与版本检查 ─▶ 编辑事务 (EditorPatch) ─▶ 单一作品状态源 + 统一撤销栈
外部 Agent ↔ arkarchive-mcp ┘                                              │
                                                                           ▼
内置生图 ─▶ 参考图解析/拉取 ─▶ 用户二次确认 ─▶ 生图接口 ─▶ 去底/采用 ──▶ 静态校验 + 真实纹理离屏试播
```

| 模块路径 | 核心职责 |
| --- | --- |
| [`lib/story_editor/shared/`](../lib/story_editor/shared/) | `EditorWorkspaceService`、`EditorPatch` 批量编辑事务、`EditorRefTable` 稳定引用表、`SessionPermission` 权限与写租约、`CommandCatalog` 指令目录（支持紧凑索引）、`EditorMediaProbe` 魔数探测、`AgentSessionStore` 会话文件仓储 |
| [`lib/story_editor/preview_runner/`](../lib/story_editor/preview_runner/) | `StoryPreviewService` 离屏试播与检查报告、`PreviewStagePreparer` 按需准备真实纹理舞台、`StoryEngineObserver` 运行时指令与动画结束观察器、`AudioFeatureExtractor` 音频声学特征提取 |
| [`lib/story_editor/agent/`](../lib/story_editor/agent/) | `BuiltinAgentController` 工具循环与压缩控制、`DartanticChatModelAdapter` / `GuardedAiHttpClient`（含流式 SSE 重复 `tool_call.id` 规范化与 `reasoning_effort` 注入）、`ImageGenService`、`SpriteMatting`、`EditorAgentBridge` 页面桥接及全部 `Ak*` 界面组件 |
| [`lib/story_editor/mcp/`](../lib/story_editor/mcp/) | `McpIpcHost` 桌面应用内 AF_UNIX 域套接字宿主、`McpSessionAuth` 配对令牌与目录边界校验、14 工具分发与试播任务队列 |
| [`tool/arkarchive_mcp/`](../tool/arkarchive_mcp/) | 零第三方依赖的纯 Dart MCP `2025-11-25` `stdio` 服务进程与本机 AF_UNIX IPC 客户端；随 Windows/macOS/Linux 发行包同目录分发，Android 不打包 |

### 3.1 写租约、双向同步与循环控制

- **写租约与接管**：同一作品允许多个只读会话，同时仅允许一个写入者（`manual` / `builtinAgent` / `mcp`）。接管或撤权立即递增代际并作废旧会话写许可，即使 `baseRevision` 未变也拒绝迟到写入。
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
| 共享 | `asset_import` | 已登记「加入作品」附件引用、授权目录条目引用或已采用生成图引用 | 校验文件魔数、尺寸（图片 `<= 8192px`）与配额（单项 `<= 32 MiB`、作品 `<= 96 MiB`），暂存并返回 `assetRef` |
| 共享 | `story_patch` | `baseRevision`、`requestId`、`operations`、`dryRun` | 预演或提交结构、指令与素材修改，支持 `requestId` 幂等去重，返回新版本号、稳定引用与影响范围 |
| 共享 | `story_validate` | 范围、路线 | 检查编译语法、分支标签可达性、本地与官方素材键有效性及可移植包体积 |
| 共享 | `story_preview` | `range`、`route`、`profile`、`samples`、`checks` | 固定播放参数执行离屏虚拟时钟试播，返回 `reportId`、三口径时长、轨迹摘要、演出提示与关键帧 |
| 共享 | `evidence_read` | `reportId`、时间区间、`frameId`、`commandRef`、`beatRef` | 按稳定引用或时间窗调取局部完整轨迹、单帧图片与音轨事件 |
| 内置专用 | `image_propose` | `targetBeatRef`、`usage`、`prompt`、`size`、`count`、`references` | 仅在生图已配置且有写权限时暴露；`references` 仅接受受控附件、`assetRef` 或官方资源键（自动拉取瞬态缓存校验），仅创建本地提议等待用户「接受 / 拒绝」 |
| 内置专用 | `attachment_usage_propose` | `attachmentRef`、`targetUsage`、`targetBeatRef`、`reason` | 当用户忘记将上传附件勾选「加入作品」却在对话中要求放入某镜时，弹出二元确认卡请求升级用途 |
| MCP 专用 | `story_status` / `story_open` / `story_job` / `story_undo` / `story_focus` | 会话号、任务号、`baseRevision`、目标引用 | 诊断连接状态、打开已授权作品会话、轮询/取消异步试播任务、仅撤回本会话最近一次提交批次、温和请求编辑器定位高亮 |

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

## 6. 当前落地状态与验证基线（截至 `d3e16c1`）

- **静态分析与测试基线（2026-12-25，Windows x64 实测）**：
  - 全仓 `flutter analyze`：**0 问题**；`tool/arkarchive_mcp` `dart analyze`：**0 问题**。
  - `flutter test test/story_editor/ test/app/settings_platform_test.dart`：**600 项全部通过**；`tool/arkarchive_mcp/test/mcp_stdio_server_test.dart`：**16 项全部通过**。
  - 组件规范审计：全部新增与修改业务 UI 文件严格使用 `Ak*` 组件与设计 Token，禁用 Material 交互控件 **0 命中**。
- **桌面打包脚本基线**：`.github/workflows/build.yml`、`packaging/windows/installer.iss`、`packaging/linux/package.sh` 与 `packaging/macos/package.sh` 已纳入 `arkarchive-mcp` 编译步骤（详见第 7 章审查出的两项跨平台打包问题）。
- **尚未实机覆盖的平台边界**：macOS Universal 实机签名与运行、Linux `.deb` / `.tar.gz` / `AppImage` 实机接入、Android 真机多选附件与后台恢复尚未在对应硬件环境执行端到端冒烟。

---

## 7. 代码审查结果与待修复清单（2026-12-25，基于 `d3e16c1`）

本节记录对 `feat/story-editor-agent` 分支的全量代码审查结论。以下全部问题均已回查当前源码核实具体行号与触发条件；**合入主线或打 Tag 发布前，必须先解决全部 P0 问题及关键 P1 问题**。

### 7.1 P0 阻断级问题（数据覆盖、双端分裂、功能断链、主线程死锁）

1. **重开或切回作品时，旧 `workingCopy` 会静默覆盖用户后续手改与撤回状态**
   - **位置**：[`editor_workspace_service.dart:453-489`](../lib/story_editor/shared/editor_workspace_service.dart#L453-L489)、[`:809`](../lib/story_editor/shared/editor_workspace_service.dart#L809)、[`:2144-2166`](../lib/story_editor/shared/editor_workspace_service.dart#L2144-L2166)
   - **核实根因**：`applyPatch` 仍将完整 `workingProjectJson` 写入 `agent_sessions/<projectId>.json`，而用户手改与左上角撤回触发的 `syncExternalProject` 仅更新内存不写盘。切走底部 Tab 再切回（触发重新 `bindProject`）或重启重开作品时，`EditorWorkspaceService.open()` 无条件优先恢复磁盘上停留在上次 AI 修改时的旧副本，忽略编辑器传入的最新 `project`；随后 AI 一旦提交新补丁，会直接覆写编辑器并抹掉全部手改与撤回。
   - **修复方案**：内置助手实时直改模式下，`open()` 直接以编辑器传入的 `project` 为唯一真相源（仅恢复对话历史、原句索引、约束与压缩快照，停写冗余 `workingProjectJson`）。

2. **`_onAgentLivePatchApplied` 在补丁落盘后调用 `_commitPendingEdits()`，导致 UI 与工作区双向丢改**
   - **位置**：[`story_editor_page_widgets.dart:2220-2248`](../lib/story_editor/workspaces/story_editor_page_widgets.dart#L2220-L2248)、[`builtin_agent_controller.dart:1795-1823`](../lib/story_editor/agent/builtin_agent_controller.dart#L1795-L1823)
   - **核实根因**：`workspace.applyPatch()` 生成含 AI 修改的 `next` 后，回调 `_onAgentLivePatchApplied` 在第 2227 行执行 `_commitPendingEdits()`。若多选表单（`_multiFormKey`）或剧本台（`_scriptKey`）存在未失焦的脏输入，会先触发 `_change()` → `syncManualProject` 把 `workspace._project` 覆盖回不含 AI 补丁的旧状态；紧接着第 2242 行 `_restoreClampedProject(next)` 又把 UI `_project` 覆盖为不含用户输入的状态，双端同时丢改且状态分裂。
   - **修复方案**：通过 `EditorAgentBridge` 前置钩子在 `applyPatch` **之前**提交未保存表单并核对 `baseRevision`，移除 `_onAgentLivePatchApplied` 内的事后 `_commitPendingEdits()`。

3. **桌面 `McpIpcHost` 生产环境未接入作品授权 UI 与工作区解析器，且 `story_undo` 会跨批次抹掉后续修改**
   - **位置**：[`story_launcher.dart:233-238`](../lib/app/home/story_launcher.dart#L233-L238)、[`mcp_ipc_host.dart:414-422`](../lib/story_editor/mcp/mcp_ipc_host.dart#L414-L422)、[`:2169-2214`](../lib/story_editor/mcp/mcp_ipc_host.dart#L2169-L2214)、[`editor_workspace_service.dart:842-890`](../lib/story_editor/shared/editor_workspace_service.dart#L842-L890)
   - **核实根因**：
     1. `StoryLauncher` 构造 `McpIpcHost` 时未传 `workspace`、`workspaceResolver` 和带纹理的 `previewService`，且全仓 `lib/` 下零处调用 `authorizeProject(...)`（仅测试手工调用）。真实桌面用户启用 MCP 后，外部客户端只能执行 `story_status`，无法授权或打开任何作品。
     2. `EditorAgentBridge` 打开作品即默认持有 `builtinAgent` 写租约，且 `McpIpcHost._storyPatch` / `_storyUndo` 缺少向 `StoryEditorPage` 同步 `_project` 与统一撤销栈的回调。
     3. `undoLastBatch(restrictToSession: true)` 在 `_batches.reversed` 中跳过非本会话批次后直接恢复 `target.beforeProject`，会静默抹掉中间发生的用户手改或其他会话修改；且回滚后压入的新批次 `consumed = false`，连续调用两次 `story_undo` 会变成重做。
   - **修复方案**：补齐桌面端作品授权 UI、当前编辑器工作区动态注册/写租约移交与补丁回写通知；收紧 `story_undo` 为仅当全局最后一个未消费批次属于本会话且 `target.afterRevision == _revision` 时才允许撤销，并禁止对撤销记录二次撤销。

4. **`StoryEngine.advance()` 对无阻塞 `label` → `warp` 回环无步数上限，会永久卡死主线程**
   - **位置**：[`story_engine.dart:1718-1735`](../lib/story_player/runtime/story_engine.dart#L1718-L1735)、[`:2321-2329`](../lib/story_player/runtime/story_engine.dart#L2321-L2329)、[`story_preview_service.dart:2245`](../lib/story_editor/preview_runner/story_preview_service.dart#L2245)
   - **核实根因**：`_rebuildTo` 有 `maxSteps = script.commands.length * 8` 保护，但 `advance()` 的 `while` 循环无任何步数上限，`warp` 处理器仅同步回拨 `cursor = target + 1` 并立即返回。一旦脚本出现中间无对白、`decision` 或正时长 `delay` 的 `label → warp` 回跳，微任务死循环将占满 Flutter UI 线程，导致 `StoryPreviewService` 的 `maxSteps`、超时和取消全部失效。
   - **修复方案**：在 `StoryEngine.advance()` 内增加单次推进非阻塞步数硬上限，超限时中止循环、发出警告并通过 `observer` 上报 `PLAYBACK_LOOP` 截断。

### 7.2 P1 高危问题（安全边界、状态竞态、契约错位与跨平台打包）

1. **更换对话服务 URL 后点「测试并保存」会把旧 API Key 发往新地址（含保存队列竞态）**
   - **位置**：[`settings_page.dart:686-718`](../lib/app/home/settings_page.dart#L686-L718)、[`ai_settings.dart:1285-1370`](../lib/story_editor/agent/ai_settings.dart#L1285-L1370)
   - **核实根因与建议**：`_handleAiTestAndSave` 先调用 `readChatApiKey()` 取出旧密钥，再调用 `saveChatConfig()` 触发 `urlChanged` 删除旧密钥，随后仍携带旧密钥请求新地址的 `discoverModels`；且未 `await _aiSaveQueue`。应先等待 `_aiSaveQueue`、完成 `saveChatConfig` 解绑后再重读当前有效密钥，并在 `AiSettingsRepository` 内串行化读写临界区。

2. **工具批次执行中途点击「停止」会遗留未配对 `assistant(toolCalls)`，导致会话后续请求持续报 HTTP 400**
   - **位置**：[`builtin_agent_controller.dart:836-908`](../lib/story_editor/agent/builtin_agent_controller.dart#L836-L908)、[`:3739-3795`](../lib/story_editor/agent/builtin_agent_controller.dart#L3739-L3795)
   - **核实根因与建议**：含多个 `toolCalls` 的 `assistant` 消息先落盘，中途停止时 `!_isActive(generation)` 直接 `return`，未给剩余 `tool_call_id` 写入 `role=tool` 响应，破坏 OpenAI 工具配对协议。应在中断退出时补齐 `CANCELLED_BY_USER` 占位响应并落盘，同时在 `_buildRequestMessages` 中对历史残缺配对做兜底修补。

3. **移除 `maxTurns` 后缺少无进展熔断，重复只读调用或连续参数报错存在无限空转计费风险**
   - **位置**：[`builtin_agent_controller.dart:766-970`](../lib/story_editor/agent/builtin_agent_controller.dart#L766-L970)
   - **核实根因与建议**：`_earlyStopped` 仅统计试播 `blockingIssues`；模型若重复发起同参数只读查询、反复命中试播缓存或连续触发 `story_patch` 参数报错，没有终止条件。建议按「工具名 + 规范化参数 + 错误码」增加连续重复或连续报错熔断（如连续 3–4 次无进展即暂停提示）。

4. **外部同步引用漂移与 `EditorRefTable.reset()` 新旧命名空间自锁**
   - **位置**：[`editor_refs.dart:187-244`](../lib/story_editor/shared/editor_refs.dart#L187-L244)、[`editor_workspace_service.dart:2152-2154`](../lib/story_editor/shared/editor_workspace_service.dart#L2152-L2154)
   - **核实根因与建议**：`EditorRefTable.reset()` 调用 `fromProject` 从 `s1/b1/c1` 重新编号后将旧 `s1/b1/c1` 并入 `_invalidated`，导致 `isValid()` 把新分配引用全部判为失效；而 `syncExternalProject` 仅用 `matches(next)` 比较层级数量，用户手动交换指令或同数量一删一增时旧引用会静默漂移到错误对象。应引入单调递增引用计数器，并在外部同步时核对对象内容或安全失效旧引用后分配不重叠的新编号。

5. **`applyPatch` 非原子写盘与 `FileAgentSessionStore` 并发 `.tmp` 竞态及异常容错缺口**
   - **位置**：[`editor_workspace_service.dart:755-809`](../lib/story_editor/shared/editor_workspace_service.dart#L755-L809)、[`agent_session_store.dart:565-637`](../lib/story_editor/shared/agent_session_store.dart#L565-L637)
   - **核实根因与建议**：`applyPatch` 先修改内存状态并删除暂存素材文件，最后才 `await _persist()`；`FileAgentSessionStore` 并发保存同一作品时共用固定 `${path}.tmp`，且 `read()` 仅捕获 `FileSystemException`（损坏 JSON 触发 `FormatException`/`TypeError` 会直接抛错阻断打开工作区）。应按 `projectId` 串行写盘、使用唯一临时文件名、在落盘成功后再提交内存与删暂存，并在 `read()` 兜底解析异常降级为空会话。

6. **生图 URL 下载缺乏 DNS 解析后 IP 校验，且流式总超时与大 Base64 预检存在缺口**
   - **位置**：[`ai_settings.dart:129-243`](../lib/story_editor/agent/ai_settings.dart#L129-L243)、[`image_gen_service.dart:953`](../lib/story_editor/agent/image_gen_service.dart#L953)、[`:1710-1744`](../lib/story_editor/agent/image_gen_service.dart#L1710-L1744)
   - **核实根因与建议**：`validateImageDownloadUrl` 仅检查字面量主机名（外部域名 DNS 解析指向内网/`169.254.169.254` 或携带 `url.userInfo` 可绕过，同时 IPv6 `fc00::/7` 被误归入 `isMetadataOrLinkLocalHost` 导致 IPv6 局域网 HTTP 无法放行）；`_readLimitedBytes` 的 `Stream.timeout` 仅限制分片间隔而非总耗时；`b64_json` 在检查 `32 MiB` 上限前直接 `base64Decode`。应在连接前解析并校验目标 IP、将 `fc00::/7` 移回私网判断、先按 Base64 字符串长度预检体积、在分片循环中累计核对总耗时并给非 2xx `drain()` 加短超时。

7. **生图确认卡与排队队列存在 5 处卡死/失联分支，且立绘去底结果未回写桥接层**
   - **位置**：[`builtin_agent_controller.dart:3066-3176`](../lib/story_editor/agent/builtin_agent_controller.dart#L3066-L3176)、[`image_proposal_card.dart:95-102`](../lib/story_editor/agent/image_proposal_card.dart#L95-L102)、[`editor_agent_bridge.dart:1237-1320`](../lib/story_editor/agent/editor_agent_bridge.dart#L1237-L1320)
   - **核实根因与建议**：① 缺生图 API Key 时返回 `MISSING_API_KEY` 但提议仍为 `pending`，卡片 `_submitLocked` 不复位导致「接受」永久 loading；② 第 3171 行失败分支漏判 `_queuedImageProposals.isEmpty` 直接恢复模型循环，导致排队中的后续提议失联；③ `failed` 态点击「重新编辑」无效；④ `cancelled` 态无关闭/推进下一张入口；⑤ `retryActiveImageDownload` 无防重锁；⑥ `EditorAgentBridge.proposalActions` 未绑定 `onMattingApplied`，用户在去底弹窗确认后的透明图被静默丢弃。需补齐上述状态流转与 `onMattingApplied` 回写。

8. **桌面 MCP 宿主分帧 1 字节偏移、试播队列早退、Schema 参数不匹配与 Windows `AF_UNIX` 108 字节上限**
   - **位置**：[`mcp_ipc_host.dart:80-108`](../lib/story_editor/mcp/mcp_ipc_host.dart#L80-L108)、[`:224-256`](../lib/story_editor/mcp/mcp_ipc_host.dart#L224-L256)、[`:1228-1793`](../lib/story_editor/mcp/mcp_ipc_host.dart#L1228-L1793)、[`mcp_stdio_server.dart:64-160`](../tool/arkarchive_mcp/lib/mcp_stdio_server.dart#L64-L160)、[`story_preview_service.dart:1318-1351`](../lib/story_editor/preview_runner/story_preview_service.dart#L1318-L1351)
   - **核实根因与建议**：① `McpIpcHost._readContentLengthFrame` 的 `separatorLength` 多算 1 字节，遇到 `Content-Length` 分帧会吞掉 JSON 首字节 `{`（当前 CLI 默认发 NDJSON 行分帧因而测试未暴露，应与 `ipc_protocol.dart` 统一）；② `_pumpPreviewQueue` 第 1791 行在 `while` 内误写 `return;`，并发入队的后续试播任务永久卡在 `queued`；③ `mcp_stdio_server.dart` Schema 与 `McpIpcHost` 在 `asset_search`（`types` vs `type`）、`story_read`（`range` vs `ref`）、`command_catalog`（`command` vs `commandName`）、`story_preview`（漏传 `commandRefByIndex` 且丢弃 `checks`）上字段错位，且 `evidenceRead` 在 `refMap` 非空时回退匹配 `'c$index'` 造成 `1-based` 与 `0-based` 串帧；④ Windows 中文或长用户名下 `%APPDATA%\arknights_story_player\arkarchive-mcp.sock` UTF-8 字节数易超 `AF_UNIX` 108 字节上限，需在超长时回退短临时目录并写入 `endpoint.json`。

9. **Linux AppImage 返回不存在的宿主机 `/opt` 路径；macOS Universal `lipo` 合包后未重签破坏 `.app` 签名**
   - **位置**：[`settings_page.dart:888-899`](../lib/app/home/settings_page.dart#L888-L899)、[`.github/workflows/build.yml:292-306`](../.github/workflows/build.yml#L292-L306)
   - **核实根因与建议**：① Linux 检测到 `/tmp/.mount_` 时硬编码返回 `/opt/arknights-story-player/arkarchive-mcp`，但 AppImage 运行时不安装到 `/opt`（且 `--appimage-extract-and-run` 仍会返回临时目录），应同时检测 `APPIMAGE` 环境变量并明确提示 AppImage 无固定可执行路径或引导改用 `.deb`/`.tar.gz`；② macOS 工作流在 `flutter build macos` 生成已签名 `.app` 后，将 `lipo` 合并的新二进制写入 `Contents/MacOS/arkarchive-mcp` 而未重新签名，既破坏 `.app` 签名密封，也会在 Apple Silicon 上因缺少 arm64 ad-hoc 签名被系统拒绝执行，需补充 `codesign --force --sign -` 与 `codesign --verify`。

10. **共享内核三处契约缺口（`replace_asset` 跨镜覆盖、`storyValidate` 单文件配额、内置助手 `asset_preview` 音频特征）**
    - **位置**：[`editor_patch.dart:1852-1932`](../lib/story_editor/shared/editor_patch.dart#L1852-L1932)、[`editor_workspace_service.dart:1568-1689`](../lib/story_editor/shared/editor_workspace_service.dart#L1568-L1689)、[`:1979-2005`](../lib/story_editor/shared/editor_workspace_service.dart#L1979-L2005)
    - **核实根因与建议**：① `replace_asset` 在 `modifySource=false` 时对上游跨镜继承只记警告而未在目标范围起点插入覆盖指令，且遗漏双人立绘 `character.name2`；② `storyValidate` 的 `withinAssetLimit` 误用 `96 MiB` 比较总体积、未逐个检查单素材 `32 MiB` 上限，也未计入 `prtsAssets`；③ 桌面 MCP（`mcp_ipc_host.dart:1360`）已调用 `AudioFeatureExtractor` 返回音频特征，但 `EditorWorkspaceService.assetPreview` 与内置助手 `_toolAssetPreview` 尚未接入。

11. **对话面板两处交互失效（顶栏「清单」开关无响应、中文输入法 `Shift+Enter` 破坏预编辑）**
    - **位置**：[`agent_chat_panel.dart:577-590`](../lib/story_editor/agent/agent_chat_panel.dart#L577-L590)、[`:726-731`](../lib/story_editor/agent/agent_chat_panel.dart#L726-L731)、[`ak_feedback.dart:36`](../lib/app/theme/components/ak_feedback.dart#L36)
    - **核实根因与建议**：① `AkAccordion` 仅在初始化读取 `initiallyExpanded` 且无 `didUpdateWidget` / `ValueKey`，点击顶栏「约束清单」图标无法展开或收起清单；② `_handleInputKeyEvent` 先处理 `Shift+Enter` 插入换行、后检查 `_inputCtrl.value.composing.isCollapsed`，在中文拼音预编辑未上屏时按 `Shift+Enter` 会直接清空输入法组合态。

### 7.3 P2 中等边界问题与专项排查结论

- **专项核查：首轮附带漫画图片偶发调 `source_read` 称看不到图**：逐段核对 `EditorAgentBridge.sendMessage` → `BuiltinAgentController._buildUserMessage` → `_buildRequestMessages` → `DartanticChatModelAdapter._toDartanticMessage`，**首轮与重发的代码构造路径完全一致，不存在首轮丢图或异步清空竞态**。建议同步消除三处客户端诱导因素：① `_composeUserPromptText`（[`builtin_agent_controller.dart:671-684`](../lib/story_editor/agent/builtin_agent_controller.dart#L671-L684)）明确注明图片已按顺序附在当前用户消息视觉输入中、无需调用 `source_read`；② 调整排在首位的 `source_read` 返回 `"text": null` 的消极提示文案；③ `_buildUserMessage`（`:622`）统一使用 `detectImageMimeType(bytes)` 魔数校验替代扩展名 MIME 推断。
- **`CommandCatalog` 与播放器运行默认值偏差**：[`command_catalog.dart:379-494`](../lib/story_editor/shared/command_catalog.dart#L379-L494) 中 `delay.time`（目录写省略为 `1s`，播放器 `story_engine.dart:2280` 实际为 `0`）、`playmusic.crossfade`（目录 `0` vs 播放器 `0.4`）、`backgroundtween`/`imagetween` 的 `duration`（目录 `1s` vs 播放器 `0`）、`focusout`（目录写 `fadetime=0.5` vs 播放器读 `duration=0`）、`cameraeffect.keep`（目录 `true` vs 播放器 `false`）需按引擎真实语义校准。
- **网络、协议与底层防护细节**：[`image_gen_service.dart:1410-1420`](../lib/story_editor/agent/image_gen_service.dart#L1410-L1420) `/images/edits` 的 `MultipartFile.fromBytes` 应按魔数显式设置 `contentType`（避免默认 `application/octet-stream` 被严格网关拒绝），`stripImageMetadata` 需补充 WebP 元数据清理并留意 JPEG EXIF 旋转方向；[`chat_model_adapter.dart:619-677`](../lib/story_editor/agent/chat_model_adapter.dart#L619-L677) SSE 去重器应按 `(choiceIndex, toolCallIndex)` 隔离而非全局 `seenIds`；`_buildRequestMessages` 应将压缩摘要合并进主 `system` 消息避免发送双 `system` 消息；[`story_launcher.dart:1737-1763`](../lib/app/home/story_launcher.dart#L1737-L1763) `_resolveOfficialAsset` 需校验 `refId` 合法字符并补齐 `cutin` 分支；[`editor_refs.dart:515-523`](../lib/story_editor/shared/editor_refs.dart#L515-L523) `SessionPermission.allowsImportPath`（桌面 MCP 入口前已有 `McpSessionAuth` 真实路径保护，此处属共享层底层防线）应补齐 `..` 段拦截与 Windows 大小写折叠，并在读取本地素材前先校验 `file.length() <= maxAssetBytes`。
- **资源回收、去底性能与撤销细节**：[`editor_agent_bridge.dart:351-383`](../lib/story_editor/agent/editor_agent_bridge.dart#L351-L383) `_prepareAgentPreviewStage` 触发 `12s` 超时后需对迟到完成的 `prepareFuture` 注册 `.dispose()`；`StoryPreviewService._runWithPrepared` 早退分支需补调 `engine.dispose()`；为 `StoryPreviewService._reports`、`ImageGenService._proposals` 与 `EditorWorkspaceService._snapshots`（修复 `if (oldest != 0)` 在版本 `0` 存在后不再淘汰的缺陷）增加有界容量淘汰；[`sprite_matting.dart:239-249`](../lib/story_editor/agent/sprite_matting.dart#L239-L249) 边缘采样应由 `O(W×H)` 改为遍历四条边 `O(W+H)` 并在弹窗滑块拖动时防抖/后台计算；[`story_editor_page.dart:596-618`](../lib/story_editor/story_editor_page.dart#L596-L618) `_history` 应先判断栈非空再停止助手，并在运行中执行 `redo` 时同样先停止助手；`assetSearch` 官方目录应补齐 `fx` 分类；[`agent_markdown.dart:597-613`](../lib/story_editor/agent/agent_markdown.dart#L597-L613) 链接需接线 `http/https` 白名单回调，运行中思考强度下拉应传 `AkMenuButton(enabled: false)`。
- **CI 门禁与关联文档清理（P2/P3）**：[`.github/workflows/build.yml`](../.github/workflows/build.yml) 建议补充 `flutter test test/story_editor/` 与 `tool/arkarchive_mcp` 自动化测试门禁；同步清理 [`docs/settings-and-updates.md:92-93`](settings-and-updates.md#L92-L93) 重复的 Windows 产物说明、更新 [`docs/code-structure.md:26`](code-structure.md#L26) 旧“合并交付”措辞，并在 [`AGENTS.md`](../AGENTS.md) 模块索引中补入 [`docs/story-editor.md`](story-editor.md)。

# 设置、应用更新与发行

本文是设置、关于页面和应用更新的维护文档，保留偏好存储、平台差异及发布产物与客户端的约定。缓存目录和清理行为见 [asset-cache.md](asset-cache.md)，观看进度见 [story-player.md](story-player.md)。用户安装说明继续维护在 `README.md`。

## 代码入口与设置存储

| 位置 | 职责 |
| --- | --- |
| `lib/app/home/settings_page.dart` | 播放偏好、创作设置、缓存设置、数据备份、关于与更新操作 |
| `lib/app/backup/` | WebDAV / S3 远程备份配置、安全密钥存储、清单增量同步与备份界面 |
| `lib/story_player/data/playback_settings.dart` | 偏好默认值、JSON 解析及范围校验 |
| `lib/story_player/data/asset_store.dart` | 设置和观看进度持久化、串行写入，并定义清空缓存保留记录集合（含 `aiSettingsRecordUri`） |
| `lib/app/update/app_update.dart` | 项目链接、Release API 与订阅备用通道、版本比较、代理多源下载、sha256 校验与取消 |
| `lib/app/update/app_update_io.dart` | 下载路径、Android ABI 探测、sha256 计算、平台文件操作与 Android 安装通道 |
| `.github/workflows/build.yml` | 构建矩阵、签名、产物与 tag 发布 |
| `packaging/windows/installer.iss`、`packaging/linux/package.sh`、`packaging/macos/package.sh` | Windows 安装器、Linux 包装与 macOS DMG 包装 |
| `lib/story_editor/agent/ai_settings.dart` | 剧情助手偏好模型、端点校验与 AI 密钥安全存储 |
| `lib/story_editor/shared/agent_session_store.dart` | 作品会话子项持久化隔离（`agent_sessions/` 与 `agent_temp/`） |

播放设置默认值为总音量 0.8、BGM 0.75、音效 0.85、自动等待 2 秒、打字间隔 40ms。读取时校验有限数值，音量限制在 0–1，自动等待为 1–5 秒，打字间隔为 10–80ms；无效字段回退默认值。自定义博士称呼保存在 `doctorName` 字段（默认空串，等价于「博士」，剥离富文本尖括号与换行并限制 16 字），清空媒体缓存时保留并随「应用偏好」参与远程备份。新增字段必须保持旧 JSON 可读，并同步默认值、界面和序列化。

「缓存设置」中的「每部作品的素材上限」使用同一份偏好 JSON 的 `editorAssetLimitMiB` 字段，接受 1–4096 的整数，默认 1024 MiB（1 GiB）。旧配置或无效值回退到默认值。清空媒体缓存后保留该设置。它只限制每部作品的素材，与离线缓存占用无关。具体计量方式见[剧情编辑器](story-editor.md)。

外观主题保存在同一份偏好 JSON 的 `lightTheme` 字段中；缺失、无效或为 `false` 时使用原有暗色，`true` 时使用明亮色。加载偏好及切换设置后更新应用主题，清空素材缓存时保留该字段。剧情演出画面保留独立配色。

启动自动检查更新开关保存在同一份偏好 JSON 的 `autoCheckUpdate` 字段中，默认 `true`（旧 JSON 缺失或非布尔值时回退 `true`），清空媒体缓存时保留并随「应用偏好」参与远程备份。「关于 → 应用更新」卡片提供对应开关；开启时仅在每次冷启动且版本信息与偏好均加载完成后静默检查一次。无更新或检查失败时保持静默；若检测到新版本且当前仍停留在首页顶层（未进入子路由或手动操作检查更新），弹出 `AkDialog` 提示版本变更与限高可滚动的更新说明，用户勾选「不再提醒」并点击「取消」时自动关闭并持久化 `autoCheckUpdate`，点击「立即更新」（方案 A）时保持开关不变、跳转到「关于 → 应用更新」并直接开始前台下载。

发现新版本时，「关于 → 应用更新」卡片按「版本标题 → 下载操作区（置顶，主推荐安装包按钮为 `primary`）→ 分隔线与更新内容」排列，确保长更新说明下下载入口首屏可见。

剧本阅读偏好同样保存在同一份偏好 JSON 中（旧 JSON 缺省时自动回退默认值）：

- `storyOpenMode`（默认 `theater`，可选 `theater` / `script`）：剧情馆与离线列表点击幕次时的默认打开模式（剧场播放 / 剧本阅读），「基础设置」中可直接切换。
- `readerFontSize`（默认 `16`，范围 `13–24`）：剧本阅读模式正文字号。
- `readerShowAvatars`（默认 `true`）、`readerShowCg`（默认 `true`）：是否显示人物头像与内联 CG 缩略图。
- `readerBranchExpandMode`（默认 `first`，可选 `first` / `all` / `collapsed`）：选项分支默认展开策略。

创作设置同样保存在同一份偏好 JSON 中，用于减轻创作页顶栏与弹窗负担：

- `editorPreviewRange`（默认 `fromBeat`，可选 `beat` / `fromBeat` / `full`）：创作页「全屏试播」的默认范围；试播音量、打字间隔与自动等待复用基础设置。
- `editorInheritedDragAction`（默认 `ask`，可选 `ask` / `override` / `gotoSource`）：舞台拖动继承对象时的默认处理策略。
- `editorStageSnap`（默认 `true`）：舞台拖动吸附对齐开关，桌面端按住 `Alt` 仍可临时关闭。
- `editorExpandAdvanced`（默认 `false`）：检查器「高级」字段分组是否默认展开。
- `editorExportEmbedPrts`（默认 `false`）：导出 `.json` 作品时是否默认勾选打包引用的 PRTS 官方素材。
- `editorFfmpegPath`（默认空串）：桌面端视频导出手动指定的 FFmpeg 可执行文件路径，留空时依次自动探测应用内置托管目录（`tools/ffmpeg/`）与系统 `PATH`。

「创作设置」还提供「剧情助手」与桌面端「外部 Agent（MCP）」配置，其非敏感字段统一保存在 `aiSettingsRecordUri`（`https://local.invalid/story-editor-ai-settings-v1`）指向的本地 JSON 记录中，包括多供应商对话配置（`chat.providers`、`chat.activeProviderId`：支持 `openaiCompletions`、`openaiResponses`、`anthropicMessages`、`googleGenerativeAi` 四种协议、预设模板、独立 `compat` 兼容项、`lastLatencyMs` 及带 `protocol` 的 `capabilityCache`；另提供面向新手的「快速配置」弹窗，精简内置 DeepSeek / Kimi / 智谱三家官方快照并在验证通过时通过 `autoEnableChat` 自动开启 `chat.enabled`，专业配置支持按需从 `models.dev/api.json` 拉取单模型参数而不随包打包全量目录）、按模型保存的能力与思考参数配置（`modelProfiles`：支持图片输入 `supportsVision`、支持思考 `supportsThinking`、自定义思考强度候选列表 `reasoningEfforts`、默认思考强度 `reasoningEffort`、思考预算 `thinkingBudgetTokens` 与最大输出 `maxOutputTokens`）、生图服务配置与状态（`status` 及高级参数 `supportsEdits`、`sendResponseFormat`、`supportsTransparentBackground`，本次未改为多供应商）、桌面本机 Streamable HTTP MCP 公开配置（`mcp`：开关、监听端口默认 `38471`、按作品授权集合 `authorizedProjectIds` 与本地素材导入目录白名单 `allowedImportDirs`）以及已验证能力缓存。这些偏好属于用户设置，**清空媒体缓存时必须保留**，并随 `clearCache` 的保留集合与旧 JSON 兼容规则一起维护。API Key 不写入该记录，通过 `flutter_secure_storage` 按独立键名隔离存储：对话供应商使用 `story_editor_ai_chat_provider_key_v2_<sanitizedId>`，生图服务继续使用 `story_editor_ai_image_api_key_v1`；不同供应商与生图之间互不复用，修改同一供应商服务地址时解除该供应商旧密钥绑定，系统安全存储不可用时仅在当次运行内存暂存而不落盘明文。桌面 MCP 已移除 Bearer Token 鉴权（无需安全存储令牌），备份快照会携带 `mcp` 配置元数据，但远程备份恢复在覆盖与合并模式下均保留本机 `mcp` 配置与端口/路径授权。`AiSettingsRepository` 对读写操作内部串行化以消除并发覆盖。内置助手与生图服务不再提供全局图片外发开关，默认允许向模型发送图片（受当前模型的图片输入能力配置或探测结果约束）。

发行产物名以 `.github/workflows/build.yml` 为准：Windows 为 `arknights_story_player-v<版本>-windows-x64.zip` / `-setup.exe`，Linux 为 `-linux-x64` 或 `-linux-arm64` 的 `.deb`、`.AppImage`、`.tar.gz`，macOS 为 `arknights_story_player-v<版本>-macos-universal.dmg`。

设置入口按“基础设置”“创作设置”“缓存设置”“数据备份”“关于”排列。基础设置集中主题、博士称呼、音频和演出速度；创作设置集中编辑器偏好与本地草稿存储信息（桌面端提供打开草稿目录）；数据备份提供 WebDAV 与 S3 兼容存储的手动备份和恢复。备份范围简化为「配置」「创作」「剧情相关」三项且至少保留一项：「配置」包含应用偏好、创作助手多供应商与生图配置（含 API Key），默认不勾选，避免未显式开启前把密钥上传到远端，仅在可信的私密 HTTPS WebDAV/S3 服务中启用；「创作」包含本地草稿结构、编辑定位与随稿素材，不含作品级对话历史（`agent_sessions/` 与 `agent_temp/` 不参与扫描和备份）；「剧情相关」包含观看断点、已读完剧情、个人收藏与台词摘录。旧版分别保存阅读进度、个人收藏、创作与应用偏好的 4 开关 JSON 会自动迁移为 3 项。AI 配置连同各对话供应商与生图 API Key 打包为内容寻址 JSON 对象（`objects/<prefix>/<sha256>`），在清单新增可选 `aiSettings` 字段（`backupSchemaVersion` 保持 1 以兼容旧远端清单），日志、进度、错误消息与最近记录均不输出密钥明文；WebDAV 与 S3 自身的连接凭据不进入备份快照。结构化对象与素材均采用 SHA-256 内容寻址去重、最后提交 `manifest.json` 原子切换，收藏清单字段向后兼容 v1 协议，备份前基于清单元数据启发式比对远端数量差异并提示损坏草稿，二次备份会跳过未变更的 AI 配置对象；恢复采用先全量下载校验（含 AI 配置对象摘要）再统一落盘的两阶段流程，AI 配置在智能合并模式下按供应商 id 合并并保留本地独有供应商与本地已有密钥，覆盖模式则清理远端不存在的旧供应商密钥。备份连接密钥通过 `flutter_secure_storage` 托管，macOS 关闭 `usesDataProtectionKeychain` 以兼容无签名构建，Android 关闭 `allowBackup`，安全存储不可用时仅在当次运行期内存暂存而不落盘明文并提示。

本地记录借用 `FileCache` 的 URI 键存储，并非真正发往这些地址的接口：

| 键 | 内容 |
| --- | --- |
| `https://local.invalid/story-cache-settings` | 下载并发设置 |
| `https://local.invalid/story-playback-settings-v1` | 播放偏好 |
| `https://local.invalid/story-playback-progress-v1` | 各篇观看断点 |
| `https://local.invalid/story-completed-v1` | 已读完剧情集合 |
| `https://local.invalid/story-mobile-data-approved-v1` | 移动数据批准状态 |
| `https://local.invalid/story-backup-config-v1` | 远程备份公开配置（不含明文密码/密钥） |
| `https://local.invalid/story-backup-state-v1` | 最近一次备份或恢复的结果记录 |
| `https://local.invalid/story-backup-secrets-fallback-v1` | 历史版本遗留的降级密钥键（现行实现不再写入明文，读写时主动清理） |
| `https://local.invalid/story-collections-v1` | 个人收藏（章节、人物）与台词摘录本（含批注与标签） |
| `https://local.invalid/story-editor-ai-settings-v1` | 剧情助手与生图非敏感偏好（`aiSettingsRecordUri`，定义于 `lib/story_player/data/asset_store.dart`，不含 API Key） |

这些记录在清空媒体缓存时保留，目录迁移要等待已有写入。不能只改 URI 的版本后缀而不处理旧数据。原生目录配置另外保存在 `story_cache_directory.json`。关于页中的项目、反馈和发布链接由 `AppUpdateLinks` 集中定义，仓库地址变更时一起检查 API 地址和外部链接。

## 检查更新与下载流程

`PackageInfo` 提供当前应用版本，`AppUpdateClient.check` 先请求 GitHub `repos/<仓库>/releases/latest`，超时为 15 秒；解析 tag 后使用 `compareVersions` 比较版本。更新判断依据版本值，不能按字符串字典序比较，也不按发布时间判断。

主通道失败时自动改用 Release Atom 订阅（`releases.atom`）备用通道：HTTP 403（匿名限流，常见于代理/VPN 共享出口 IP）、超时或网络异常都会切换，用户无需关闭代理重试；404（尚未发布）与版本号缺失属于确定结论，不再重试。备用通道从发布链接提取完整版本标签并跳过非版本条目，只提供标签与说明，下载链接按工作流产物命名约定（`arknights_story_player-v<版本>-<平台>-<架构>.<扩展>`）构造，命名规则变化必须与 `.github/workflows/build.yml` 一起维护；该路径资产没有大小与 sha256，进度依赖响应 Content-Length。两个通道都失败时合并双方错误提示。

产物匹配依赖文件名：

- Android 先筛选 `-android-`，通过 `getprop ro.product.cpu.abilist` 选择支持的 ABI，再优先匹配 `-<abi>.`。找不到时回退 universal，再考虑唯一候选；探测失败同样优先 universal。
- Windows 筛选 `-windows-`，同时发布便携 ZIP 与 `-setup.exe` 安装器时展示两者；仅有一个候选时直接选中，否则转到发布页面，不自动判断桌面 CPU 架构。
- macOS 筛选 `-macos-`，当前仅发布通用 DMG（`-macos-universal.dmg`），直接选中并下载到下载目录，完成后通过「打开所在文件夹」手动挂载安装。
- Linux 筛选 `-linux-`，候选为多个架构或包格式时转到发布页面。
- 未定义发布产物的平台转到发布页面。新增平台必须同步 `updateAssetPlatformToken`（`lib/app/update/app_update.dart`）、`selectPreferredUpdateAsset` 和工作流。

应用内下载覆盖 Android 与桌面端，iOS 交给系统浏览器。GitHub API 提供 `digest` 时，GitHub 下载地址依次经过 `githubProxyPrefixes` 中的公开加速代理，全部失败后直连兜底；每次下载完成后先校验 sha256 再落盘。没有 sha256 的资产（包括 Atom 备用通道构造的资产）不经过公开代理，直接从原始地址下载。非 GitHub 地址单源直连。单源失败（HTTP 错误、连接或传输异常、建连 15 秒超时、空闲 30 秒无数据、sha256 不一致）自动换下一个源，全部源失败才报错并清理临时文件。下载按 256 KB 或 200ms 粒度汇报进度，界面再按 3 秒滑动窗口计算速度与剩余时间并显示当前下载源。换源时重置统计，从头下载。

- Android 下载到应用专属外部目录（无公共下载目录写权限，`UpdateFileStore.downloadDirectory` 回退 FileProvider 可访问的应用内部支持目录），完成后自动拉起系统安装器，也可手动点「安装」；需要 `REQUEST_INSTALL_PACKAGES` 权限与 FileProvider（路径配置 `@xml/update_file_paths`），安装通道为 MainActivity 的 `app_update/install` MethodChannel，首次安装需「未知来源」授权，失败时保留手动按钮兜底。
- Windows 下载到系统下载目录，`-setup.exe` 可直接「运行安装程序」（Inno Setup 为 per-user 安装，无需管理员）；便携 ZIP 保持手动解压。
- 下载完成后的重试、换源与取消都必须保持可重试；UI 销毁后异步返回不能继续更新已释放状态。

更新服务依赖 GitHub API 与下载地址可用。解析失败、网络异常、取消和目标文件冲突应保持可重试，不能把失败显示成「已是最新版本」。

## 发行约定与现有限制

当前工作流固定 Flutter 3.47.9；构建环境要求同时检查 `pubspec.yaml` 的 Dart 约束和锁文件，不自动升级依赖。Windows 的 `just_audio_windows` 固定在 Git 提交，升级时要单独验证真实音频播放。

推送 tag 触发构建，Android、Windows、Linux x64、Linux arm64 和 macOS 全部成功后发布该 tag 的 GitHub Release；发布说明优先读取 `.github/release-notes/<tag>.md`。当前工作流没有 iOS 发行任务，不将源码平台目录写成已有安装包承诺。

- Android 同时构建分 ABI APK 和 universal APK，使用固定上传密钥签名并校验；分 ABI 构建使用 `--split-per-abi -P force-version-code-ignoring-abi=true`。安装包升级还取决于 application ID、签名和版本码，不能只增加展示版本。
- Windows 发布完整便携 ZIP 和 Inno Setup 安装器，便携版包含运行所需 DLL 与数据，不能只分发 EXE。
- Linux 分别构建 x64 和 arm64，包格式由 `packaging/linux/package.sh` 决定。修改包装后运行 `bash packaging/linux/package_test.sh`，并在对应系统验证安装与桌面入口。
- macOS 在 `macos-26` runner 上以无签名（Ad-hoc）方式构建 Universal `.app`，再由 `packaging/macos/package.sh` 打包为 DMG（`arknights_story_player-v<版本>-macos-universal.dmg`）。修改包装后运行 `bash packaging/macos/package_test.sh`。
- 客户端匹配文件名与工作流必须一起维护。当前 Android x86_64 产物名使用 `-android-x64.apk`，ABI 匹配器寻找 `-x86_64.`，因而会退到 universal；这是现有限制，后续修复需覆盖命名与选择测试。

版本来源为 `pubspec.yaml` 的 `version: <展示版本>+<构建号>`。发布时核对 tag、展示版本、Android 版本码和产物名一致，不能仅凭旧文档推断真实 Release 已上传的文件。Android 当前还通过 `-P force-version-code-ignoring-abi=true` 保持各 ABI 版本码一致；改动时检查 Android 工程和工作流的配合。

## 修改后的验证

```sh
flutter test test/app/settings_platform_test.dart test/app/app_update_page_test.dart test/app/app_update_test.dart test/app/backup_protocol_test.dart test/app/backup_service_test.dart test/app/backup_settings_test.dart
```

偏好改动还需回归 `test/story_player/data/cache_control_test.dart`，检查重启读取、无效 JSON 和清空缓存后保留。更新改动覆盖相等/新旧版本、无可用产物、多个候选、ABI 探测失败、下载取消与错误恢复，以及备用通道、代理多源回退、sha256 校验与下载源提示。静态测试不能替代设备上的系统安装器、真实代理连通、打开文件和 Android 同签名升级验收。

历史入口：`2a74af6` 引入关于与更新，`1834c44` 调整 Android 更新体验。真实产物名称始终以工作流、包装脚本及实际 Release 为准；变更后同步用户首页对应说明。

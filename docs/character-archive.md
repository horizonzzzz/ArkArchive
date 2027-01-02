# 人物档案

本文是人物档案模块的唯一维护文档，记录当前实现、数据更新流程和后续开发约束。功能以人物为单位组织资料、立绘和已识别出场，并支持从台词节选进入剧情回放。

## 当前能力与边界

- 主导航第二项为「人物档案」。列表支持姓名、英文名、公开别名和形态名称搜索，以及类型、职业、阵营、星级筛选和排序；职业与星级须由同一形态同时满足。
- 页头固定，搜索和人物类型快捷切换始终可见；职业、阵营、星级集中在筛选面板，排序独立操作。应用干员条件自动切换到干员；切换到其他类型前须确认清除这些条件。空结果可分别清除搜索和筛选，筛选面板重置不改变搜索与排序。
- 详情顶部仅保留核心身份标签（干员为 `职业 · 星级` 与 `阵营`，NPC 为 `剧情角色` 与 `阵营`），数量统一由 Tab 角标承接。干员详情提供形态切换、分层档案、模组故事（专属模组优先、默认证章置后）、多语种语音台词与按需试听（基于共享缓存）、立绘与时装画廊（支持类型筛选与全屏缩放）、按篇章分组的出场及每幕最多三条台词节选，并可通过出场区「全部台词」按钮跳转到剧情馆全文检索查看该人物的全部已识别台词。NPC 自动隐藏模组与语音栏，保持档案、立绘、出场三栏。出场按人物聚合，切换形态不改变出场记录。
- 索引、全部人物文本（含模组、语音中文台词与时装文案）及扩展档案（集成战略数据包与倒排索引）随应用发布，可离线搜索和阅读。详情按需解析，读取缓存最多保留 12 份；立绘/时装图与多语种语音音频（含联动干员基于上游 `voicePath` 解析的 `audioDir`）均按需联网并复用 `AssetStore` 共享缓存（`story_assets/_shared/`），缺图或缺语音优雅降级，不打入安装包。清理单篇剧情缓存不会删除内置文本。
- 档案正文、别名与立绘直接展示；出场按篇章折叠导航，展开篇章即可查看全部节选。
- 回放返回后保留列表搜索、筛选、滚动位置，以及详情形态和章节展开状态。

- 人物详情页顶栏支持收藏人物，列表页顶栏提供「个人收藏与摘录」快捷入口；收藏记录除保存 `characterId` 外冗余记录姓名与别名快照，NPC 更名时自动按名称/别名回退匹配，无法匹配时保留移除入口。人物列表网格卡支持桌面右键与移动端长按快捷查看详情、收藏/取消收藏、搜索全部台词、按同阵营筛选与复制人物名；详情页立绘支持点击与右键/长按放大及切换，出场台词片段支持右键与标题栏长按（保护正文 `SelectableText` 划词）进行回放、收藏摘录与复制台词出处。

当前未实现远程档案更新、外部链接、完整图片/语音离线包、拼音搜索和播放器内点击说话人进入人物页。干员在剧情中的限定形象尚未完整归入画廊。

## 代码入口与数据契约

| 位置 | 职责 |
| --- | --- |
| `lib/app/character/character_archive_data.dart` | 人物模型（含模组、多语种语音与时装立绘元数据）、包内数据读取、搜索筛选与排序 |
| `lib/app/character/character_voice_player.dart` | 干员语音单实例试听控制器（共享缓存与 `.mp3`/`.wav` 回退） |
| `lib/app/character/character_archive_page.dart`、`character_detail_page.dart`、`character_archive_widgets.dart` | 列表、详情（含模组/语音/立绘与时装画廊）和共享组件 |
| `lib/app/character/character_archive_paths.dart` | 客户端与构建器共用的详情路径和语音候选地址规则 |
| `lib/app/character/character_replay.dart` | 校验节选并定位剧情指令 |
| `lib/app/lore_extra/` | 扩展档案索引格式（`lore_extra_format.dart`）、倒排检索引擎（`lore_extra_search.dart`）与集成战略档案模型/页面（`roguelike_archive_data.dart`、`roguelike_archive_page.dart`） |
| `lib/app/home/story_launcher.dart`、`story_player.dart` | 导航集成、集成战略入口、回放入口与进度保护 |
| `tool/build_assets.dart`、`tool/asset_pipeline/` | 统一更新、验收、预览和发布四组随包产物 |
| `tool/character_index/` | `build.dart` 构建人物与扩展档案、`catalog.dart` 归属/模组/语音/时装与扫描、`artwork.dart` 图片验证、`lore_extra.dart` 集成战略与扩展倒排索引、`bundle.dart` 同步打包、`draft_npc.dart` 起草 NPC |
| `assets/characters/`、`assets/lore_extra/` | 已验收的包内人物档案与集成战略/扩展索引快照 |
| `test/tool/character_index_tool_test.dart`、`test/app/character_*_test.dart`、`test/app/lore_extra_test.dart` | 构建、真实资源、界面、扩展档案与回放回归测试 |

构建脚本已将第一期扩展档案合并至同一流程：一次 `build.dart --verify-art` 同时输出 `index.json`、`details/*.json`（含 `modules`、`voiceLangs`、`voices` 与 `kind: 'skin'` 时装立绘）、`lore_extra/`（`roguelike/index.json`、`<topicId>.json.gz`、`search_index.bin.gz`、`manifest.json`）、`report.json` 及人工复核 CSV；可用 `--skip-lore-extra` 仅调试基础人物表。统一入口调用 `bundle.dart` 校验人物档案，并在暂存区生成同级的 `lore_extra/`。manifest 记录索引及逐个文件的 SHA-256，版本由内容决定，与生成时间无关。报告和构建目录不是线上数据服务。

人物、形态和别名必须区分：一人一张卡，同体干员单位放入 `forms`，公开真名或称号用于搜索及台词归属。干员 ID 为 `op:char_...`，NPC ID 来自规范化名称的 URI 编码。NPC 详情文件名使用 ID 的完整 SHA-256（`npc_<hash>.json`），避免 Flutter 再次转义后超过 Windows 文件名限制；客户端必须读取索引的 `detailFile`，不能自行拼接路径。NPC 更名可能改变 ID，新增收藏或外部链接前须设计迁移映射。

扫描复用 `StoryScript.parse`。每幕节选取首句、末句和中间最长句，同长取靠后一句，再按剧情顺序排列；不足三句不重复。节选记录从 0 开始的 `commandIndex`、从 1 开始的原始行号、说话人和文本；脚本 SHA-256 来自原始字节，不能与正常观看断点的指令指纹混用。

回放先校验脚本哈希，并检查目标指令的说话人与台词。脚本变化时，仅在原始行可消歧或内容唯一匹配时重新定位，否则从头观看并提示。播放器按第一个可用选项重建分支，无法到达的台词也回退到开头。档案回放期间，推进、跳转、后台切换、结束与退出均不得写入或清除原观看断点，也不提供原断点恢复入口；只有确认「继续观看」会替换本篇断点后，才恢复正常进度保存。

## 数据来源与人工维护

元数据来自 `torappu.prts.wiki`：`character_table`、`char_patch_table`、`handbook_info_table`、`handbook_team_table`、`story_review_table`、`uniequip_table`、`charword_table`、`skin_table` 和 `roguelike_topic_table`；集成战略月度小队谈话与结局图鉴短文本复用剧情脚本源。NPC 资料来自 PRTS「剧情角色一览」的 MediaWiki API；脚本复用剧情仓库的主源及 jsDelivr、GitHub raw 回退。具体请求地址和输入 SHA-256 写入构建报告。

| 文件 | 维护内容 |
| --- | --- |
| `tool/data/form_merge.json` | 人工确认的异格同体关系；官方 patch 关系可直接合并 |
| `tool/data/character_aliases.json` | 已核实、可公开展示和搜索的真名、英文名及简称 |
| `tool/data/npc_extra.json` | 边缘人物建卡、伪装称呼归属、已有 NPC 补图或别名 |
| `tool/data/character_blocklist.txt` | 占位名及群体称呼，一行一个，支持 `#` 注释 |
| `tool/data/npc_group_patterns.txt` | 群体称呼排除正则 |

不能按姓名子串、近似名称或台词热度猜测身份；英文名的 `the` 模式只生成待复核异格候选。别名冲突、缺失目标、重复、链式或循环关系会导致构建失败。问号、群体和无法确认身份的称呼保留在未归属报告，不自动生成空资料卡；有资料但零条已识别出场的人物仍保留。

`npc_extra.json` 有三种写法：

```json
{
  "新人物名": { "faction": "已确认阵营", "avg": "avg_npc_123_1", "aliases": ["公开别名"] },
  "“凯尔希”": { "mergeInto": "op:char_003_kalts" },
  "已有 NPC 名": { "avg": "avg_npc_456_1" }
}
```

示例资源 key 仅说明格式，录入前须核实。新人物的 `faction`、`avg`、`aliases` 均可省略；同名已有 NPC 只补充资料，不另建卡。`mergeInto` 必须指向已有完整人物 ID；归并称呼用于台词归属，也进入别名和搜索，节选保留原说话人。带引号本身不构成归属依据。

人工复核流程：

1. 构建后运行 `dart tool/character_index/draft_npc.dart --report=build/assets/archive/report.json --out=build/assets/archive/npc_extra.draft.json --csv=build/assets/archive/npc_extra.candidates.csv`，检查 `build/assets/archive/npc_extra.draft.json` 和 `npc_extra.candidates.csv`。默认收录阈值为 30 句或 3 篇；立绘共现建议要求占比至少 0.6、计数至少 5，且模型复用度不超过 2。草稿不直接参与构建，仍须逐条复核。
2. 在 `people_lookup.csv` 查询已有角色和完整 ID，在 `unmatched_speakers.csv` 查询未归属称呼；完整篇目和全部共现 key 见 `report.json` 的 `unmatchedSpeakers`。CSV 只提供样本及前三个共现 key；共现表示发言时立绘在场，不能证明是发言人。
3. 核对相关剧情后，选择建卡、公开别名或 `mergeInto`，复制草稿前删除 `_evidence`。归属按称呼全局生效，当前不能按篇章区分同名人物；尤其应复核「主教」「班主任」「大审判官」「赦罪师」等职务称呼，无法确认则保留未归属。
4. 补图时结合 `avg_keys.csv` 的 `useStories`、`coSpeakers`、`topCoSpeakers`、`boundTo` 与实际图片确认。普通 `avg` 会枚举同款 `_1` 至 `_4` 候选并验证；带 `#`/`$` 的复杂 key 缺少 `avg_character_table` 映射，当前不绑定。舞台统计近似播放器 `character`/`charslot` 语义，槽位别名存在差异。
5. 每批修改后重建、检查报告、打包并回归测试；新增 `avg` 必须联网校验新 URL。用 PowerShell 读取完整报告时使用 `ConvertFrom-Json -AsHashtable`，避免仅大小写不同的键发生冲突。

起草工具使用 `--参数=值` 格式，可配置 `--report`、`--out`、`--csv`、`--npc-extra`、`--group-patterns`、`--min-lines`、`--min-stories`、`--avg-ratio`、`--avg-counts` 和 `--avg-max-reuse`。

## 构建、验收与打包

在仓库根目录执行一次 `flutter pub get`，之后使用 [统一资源入口](../tool/build_assets.dart)。构建会调用 Flutter 运行真实查询测试。仅验收随包文件时无需下载游戏数据或准备缓存。

| 场景 | 命令 | 是否更新随包文件 |
| --- | --- | --- |
| 提交前离线验收（默认） | `dart tool/build_assets.dart --verify-only` | 否 |
| 本地改映射表或生成器后重建 | `dart tool/build_assets.dart --offline` | 是 |
| 游戏更新，重新拉取上游表并补齐新脚本 | `dart tool/build_assets.dart --sync` | 是 |
| 定期检查同路径脚本修订或重新校验图片 | `dart tool/build_assets.dart --refresh` | 是 |
| 只预览变化 | 在以上三种重建命令后加 `--dry-run`，单独使用时离线 | 否 |
| 检查线上图片、语音和官方目录 | `dart tool/build_assets.dart --verify-remote`，可加 `--full` | 否 |
| 恢复意外中断的发布 | `dart tool/build_assets.dart --recover` | 恢复上一批 |

### 输入与验收

- 首次离线构建可导入旧的 `.cache/character-archive/` 和 `.cache/editor-materials/`。两份剧情目录以人物侧为准。缺少缓存时先运行 `--sync`。成功发布后使用 `.cache/assets/current/`，复用前逐文件核对摘要。每次构建都会重新复制当前 `tool/data/` 人工表。
- `--sync` 复用已有剧情脚本和图片校验缓存。上游未提供每篇脚本的可靠版本号，同路径修订需用 `--refresh` 从空缓存重建。离线验收无法证明外链当前可用。
- 在 `.cache/assets/work/` 使用同一份剧情目录和脚本，依次构建人物与扩展档案、严格模式剧情索引、编辑器素材，输出到 `build/assets/staging/`。校验四方人物版本、文件哈希、分片与倒排、剧情路径和脚本摘要、出场集合、逐篇台词数、形态归属、小队成员、语音目录、素材键及人物引用。再用 Agent 和 MCP 共享执行器逐条验证扩展搜索结果的 `readArgs`，按游标遍历藏品、小队和结局。
- 联网构建对新增的图片、藏品图标和语音 URL 逐一检查，其余按图片类型、主题、语音目录和语种抽样。独立健康检查使用相同抽样规则。加 `--full` 覆盖全部已验证图片、缩略图、图标和联动语音，普通语音仍抽样。媒体文件通过 HEAD 检查状态、类型和声明的内容长度，MP3 缺失时尝试 WAV。音乐只查专辑与曲目目录，漫画抽查目录、章节和首图换链，不下载媒体正文或保存签名地址。
- 联网检查区分有效、缺失、内容异常、临时失败和未检查。失败返回非零退出码，联网构建保留旧资源与快照。日常 PR 只跑离线检查，独立的 [远程健康工作流](../.github/workflows/asset-health.yml) 每周抽查，也可手动扩大范围。

### 报告与发布

`build/assets/reports/` 中的 `snapshot.json` 保存输入来源与 SHA-256，`changes.json` 比较数量、体积、增删人物、剧情修订、身份映射和新增未归属项，`result.json` 标明构建步骤和结果。联网报告为 `remote.json`，独立检查状态为 `health.json`。检查数量下降与映射变化后再提交四组随包文件，`.cache/` 和 `build/` 不入库。

预览不会更新已验收快照。正式发布持有构建锁，仅替换生成器负责的文件，保留同目录人工文件。发布前检查正式文件是否被修改，发布后复验，失败时整批回滚。跨目录替换期间应避免同时打包应用。发现 `.cache/assets/pending.json` 时保留缓存，用 `--recover` 恢复，下一次正式重建也会先恢复。

单独调试仍可使用 `dart tool/character_index/build.dart --limit 8` 或 `--help`。样本模式和跳过扩展档案的参数不能用于统一入口。人物构建报告位于 `build/assets/archive/report.json`，扫描失败时查看 `build/assets/archive-failed/report.json`。

发布前重点检查以下指标。

- `coverage.complete` 为真且无失败脚本；它仅表示 `story_review_table` 目录内脚本全部扫描成功，不保证全部人物被识别，也不包括目录外脚本。
- `namedLineCoverage` ≥70%，`top200NamedLineCoverage` ≥90%；前者分母为全部非空具名 dialogue，包含被排除称呼，后者先选台词量前 200 个称呼再计算匹配率。
- 标准形态立绘覆盖率 `baseFormPortraitCoverage` ≥95%，无依赖异格图兜底的标准形态，无未复核异格候选，非 `--skip-lore-extra` 模式下扩展脚本无缺失/空正文且扩展倒排索引非空，`remainingGates` 为空。
- 统一入口固定启用 `--verify-art`，并检查图片与扩展档案的验收统计。卡片与候选图须按 `forms` 顺序取图，不能依赖上游 JSON 键序。

当前随包数据版本为 `852380d7a3003112`：1,089 人（403 位干员、686 位 NPC），443 个干员形态，扫描 2,084 篇剧情；整体具名台词匹配率 75.33%，高频称呼匹配率 94.85%，标准形态立绘覆盖 403/403；同步内置 910 份干员模组故事、16,663 条干员语音台词（联动形态保留上游 `audioDir`）、539 套干员时装文案/立绘及 6 期集成战略档案（1,611 件收藏品及图标校验、47 支月度小队谈话含全成员人物关联、27 个结局记录，共 19,797 条含异格形态名的扩展文档倒排索引）。数量及覆盖率是该批次构建结果，上游更新后须重新验收；界面应使用「已识别出场」，不能宣称完整出场统计。

## 回归检查与后续开发

```sh
flutter test test/tool/character_index_tool_test.dart test/app/character_archive_test.dart test/app/character_replay_test.dart test/app/lore_extra_test.dart
flutter analyze --fatal-infos
```

修改身份归属或数据格式时重点检查：阿米娅三个形态、W/维什戴尔归并、真名与英文名搜索、标准形态默认立绘、伪装称呼不进入公开搜索、资源哈希及 `detailFile`。修改页面或回放时检查窄屏与文字放大、组合筛选、缺图和重试、重复台词与非默认分支降级、回放全程不写进度及确认后恢复保存。

已知待处理项：已有 NPC 的 `faction` 补充及冲突校验存在问题，修复前不要依赖人工表改阵营；复杂 AVG key 映射与按篇章区分同名称呼尚不支持。优先保证身份归属正确，再扩大收录；未确认条目继续留在报告。

历史验证边界：2026-11-11 数据批次通过 302 项测试和静态分析；此前 Web、Windows release 构建及资源校验通过，Web 做过桌面和 390px 浏览器交互检查（Web 构建支持后续已移除，新的验证不再包含 Web）。Windows 未做窗口交互验证，Android、iOS、macOS、Linux 未在该轮构建。后续修改须按受影响平台重新验证，这些记录不能替代当前检查。

# 剧情馆与应用导航

本文是剧情馆和应用导航的维护文档，供 agent 定位目录、搜索、播放入口及页面状态。播放器语义见 [story-player.md](story-player.md)，离线下载见 [asset-cache.md](asset-cache.md)，人物回放见 [character-archive.md](character-archive.md)。

## 当前能力与代码入口

剧情馆按章节浏览主线、活动、故事集、玩法剧情及其他剧情，支持搜索、分类、章节分页、逐幕播放和缓存。应用通过同一入口整合剧情馆、人物档案、剧情创作和设置；缓存页由目录、剧情与设置入口打开，保持为内部页面。剧情编辑器的存储与预览约束见 [story-editor.md](story-editor.md)。

| 位置 | 职责 |
| --- | --- |
| `lib/app/app.dart` | `MaterialApp`、应用标题和主题入口 |
| `lib/app/home/story_launcher.dart` | `StoryLauncher`、主导航、剧情馆、整章缓存、播放准备与缓存/收藏内部页协调 |
| `lib/app/collections/` | 个人收藏（章节/人物）、台词摘录本（单句与段落批注）、高还原舞台截图与分享长图渲染 |
| `lib/app/comic/` | 《泰拉记事社》官方免费漫画目录、话数进度、有界逻辑键页面缓存与竖向条漫/横向翻页双模式阅读器 |
| `lib/app/music/` | 塞壬唱片官方免费音乐馆、LRC 同步歌词解析、全局单例流式/离线音频播放器与全局迷你播放条 |
| `lib/app/media/` | `HycdnImage`（`web.hycdn.cn` 共享缓存图）、衍生馆藏收藏持久化与全应用音频互斥协调器 |
| `lib/app/story_index/` | 全量剧情全文检索格式、跨平台 GZip 解压、纯 Dart 检索引擎、台词定位与上下文面板 |
| `tool/story_index/` | 全量剧情索引离线构建脚本（`build.dart`）与检索耗时基准测试（`benchmark.dart`） |
| `lib/story_player/data/story_repository.dart` | `StoryRepository`、目录模型、脚本加载和预加载 |
| `lib/app/home/activity_images.dart` | 按剧情组 ID 映射活动封面 |
| `lib/app/theme/app_theme.dart`、`lib/app/theme/ak_control_theme.dart` | 全站主题、双主题与 HUD 语义上下文 |
| `lib/app/theme/components/`、`lib/app/theme/tokens/` | `Ak*` 品牌组件与颜色、排版、尺寸令牌 |
| `lib/app/theme/tokens/motion.dart` | `AkMotion`、`AkPageTransition` 页面过渡与减少动态效果适配 |

## 目录与标识约定

- 主目录读取 `https://torappu.prts.wiki/gamedata/latest/excel/story_review_table.json`；脚本基础地址为 `https://torappu.prts.wiki/gamedata/latest/story/`。
- 主目录只排除空的 `storyTxt`。不要按 `storyCanShow` 过滤：它标记游戏内剧情回顾是否展示，主线和干员密录也可能为 0。
- `StoryGroup` 保存章节名称、条目、`entryType` 和 `id`；`StoryEntry` 保存展示标题、`path`、`code`、`name` 和 `tag`。展示标题由剧情编号、名称和行动前后标签组成。
- 活动卡片按剧情组 ID 从 `activity_images.dart` 读取本地封面映射；密录卡片从人物档案索引按干员代号读取立绘。没有映射的章节显示文字卡片。
- `StoryEntry.path` 同时关联脚本、独立缓存、观看进度和人物出场。修改路径规则必须同步处理旧缓存和进度，不能用展示标题代替稳定标识。
- 启动时先读取共享层中的主目录和玩法目录，后台刷新 PRTS 主目录及「剧情一览」中的玩法条目；刷新失败时保留已读取的本地目录。玩法目录远端不可用时回退本地副本。缓存页面独立读取完整缓存索引，不等待目录请求。
- 分类映射在 `_categoryOf`：`MAINLINE`、`ACTIVITY`、`MINI_ACTIVITY`、`GAMEPLAY`，其他类型统一归入其余分类。新增上游类型时同时核对筛选和排序。

## 搜索、分页与页面状态

搜索对输入去首尾空白并转小写，匹配章节名或条目标题；命中章节名时显示整章，命中条目时只保留对应剧情。修改搜索时保留这一区别。

剧情馆采用统一搜索中枢（`lib/app/story_index/story_search_hub.dart`）：搜索框空输入聚焦时弹出联想浮层（会话内历史搜索、示例词，输入时实时联想剧情名与说话人）；输入非空或激活人物限定即进入结果态，顶部通过 `AkSegmentedControl` 在「剧情目录」（章节分组平铺，无分类 tab 与翻页，底部提供跨 scope CTA）与「全文检索」（带命中幕数/扩展档案条数徽标与检索中 spinner）间切换，浏览态与结果态由 `IndexedStack` 保活以保留浏览页码与滚动位置。`Esc` / 系统返回键按「关闭浮层 → 清空搜索回浏览态 → 离开章节详情」逐级回退，桌面端支持 `Ctrl+K` 聚焦搜索框。

全文检索联邦查询随应用打包的 `assets/story_index/`（AVG 剧情分片索引）与 `assets/lore_extra/search_index.bin.gz`（干员模组、干员语音、干员时装与集成战略倒排索引），顶部提供来源筛选芯片（全部来源 / AVG 剧情 / 干员模组 / 干员语音 / 干员时装 / 集成战略）。AVG 剧情部分支持空格多词 AND、引号短语、`-词` 排除、分类/文本类型/说话人筛选、窄屏折叠筛选、人物限定（由人物档案详情页「全部台词」入口直落全文检索并默认按剧情顺序排列）、内联 ±1 句上下文、幕内 20 句截断提示、引擎取消与本地切片翻页（翻页零重复检索）以及上下文预览抽屉；扩展档案命中支持一键复制出处并点击直达对应人物模组/语音/立绘与时装或集成战略页面。命中行、幕次分组头、上下文抽屉内单句以及搜索历史项均支持桌面右键与移动端长按菜单：可直接触发回放（含上下文抽屉任意相邻句回放）、收藏摘录、生成分享图、复制出处或按命中说话人筛选。点击「从此处回放」通过 `locateStoryLineReplay` 校验定位并进入 `archiveMode: true` 播放，全程保护原有观看断点。更新脚本缓存后可用 `dart run tool/story_index/build.dart --sync --strict --bundle assets/story_index` 联网增量拉取最新目录与新增脚本、重建并同步至 `assets/story_index/`。

剧情馆每页显示 10 个章节，分别记录分类的页码。搜索、分类切换和数据更新后应保证当前页有效；空结果、末页和返回原分类都需回归。分页发生在章节层级，不应拆散同一章的剧情条目。

主导航保持剧情馆、人物档案、剧情创作和系统设置四项，不额外增加移动端底栏标签。剧情馆采用二级频道菜单整合「剧情馆（剧情目录）」「集成战略」「泰拉记事社」与「塞壬唱片」四个频道：桌面端在左侧边栏「剧情馆」下直接展示二级子菜单一键切换，移动端与桌面端均可通过页头标题处的频道下拉切换器（`剧情馆 ▾` / `集成战略 ▾` / `泰拉记事社 ▾` / `塞壬唱片 ▾`）切换且页头始终保持单层 Tab；顶栏右侧仅保留「个人收藏与摘录」与「离线与缓存」两项工具按钮。塞壬唱片处于播放队列激活态时在内容区底缘挂载 44px 全局迷你播放条，点击进入同步 LRC 歌词完整播放页（支持点击歌词跳转与收藏至台词摘录本）；进入剧情演出、干员语音试听或导出素材试听时通过 `MediaAudioCoordinator` 自动暂停塞壬唱片以避免混音。剧情馆目录和章节页的「离线与缓存」按钮及设置页「缓存设置」打开同一个缓存内部页；剧情馆、章节页和人物档案页顶栏的「个人收藏与摘录」按钮打开同一个收藏内部页，返回时均回到来源页面。收藏页中台词摘录卡底部仅保留「回放」与「分享图」两项主操作，编辑、复制与删除收敛到卡片右上角菜单、整卡右键（保留正文 `SelectableText` 划词）及标题栏长按菜单；收藏章节与人物行同样提供右键/长按与更多菜单防误触取消收藏。章节卡片菜单与章节详情页支持「整章缓存」（自动跳过已缓存与导出中幕次，待入队 ≥ 5 幕时二次确认，移动网络仅提示一次）；缓存页待处理任务 ≥ 2 项时提供批量暂停/恢复与取消全部。

宽度达到 1100 时使用桌面导航；移动端玻璃导航还受平台和高对比度设置约束。页面状态由 `IndexedStack` 保留；切换导航不应重置人物筛选、目录页码或正在执行的缓存任务。`AkMotion` 尊重系统减少动态效果设置，`AkPageTransition` 不额外保留旧页面的可操作副本，避免过渡期间重复语义节点和点击目标。

剧情行将「继续观看」和「已看完」放在同一个观看状态位置：重看产生断点时优先显示「继续观看」，原有看完记录不删除；断点清除后再次显示「已看完」。离线列表采用相同优先级。剧情馆以带语义说明的图标展示已缓存或缓存中，减少与剧情编号、行动前后标签的并列数量。看完记录按 `StoryEntry.path` 保存，删除剧情缓存或清理资源不会删除记录。

## 播放入口与数据源回退

`StoryLauncher._open` 负责完整入口：加载脚本、检查可播放性、可选人物台词定位、读取正常观看断点、准备资源、打开播放器，返回后等待进度写入并刷新缓存统计。它与删除、迁移和其他播放准备互斥；后台下载本身不应阻塞已缓存剧情的播放。章节卡片与幕次行通过共享菜单构建器同时支持右侧「更多」菜单、桌面右键与移动端长按菜单：章节卡支持进入、收藏、整章缓存、删除本章缓存与复制名称；幕次行支持整行点击按默认打开模式（`storyOpenMode`）打开，行尾收敛为单个「更多」菜单，并提供剧场播放、剧本阅读、派生、单幕缓存或删除缓存、导出、清除观看进度与复制标题。直达剧本阅读走 `StoryRepository.prepareForReader` 轻量加载，点击任意句切回剧场时再补全剧场资源并精准定位。

- 已完整缓存的剧情将 `AssetStore.playbackScope` 设为 `entry.path`，优先读取该篇目录；在线试看使用共享作用域。退出或失败后必须清理作用域，避免污染下一篇剧情。
- 离线播放先在该剧情的独立目录中检查所有脚本候选地址，包括镜像；找不到脚本时提示重新缓存，不等待网络探测。
- 普通观看把断点交给播放器，由用户选择继续；人物档案回放不传入普通续播入口，且不得覆盖原观看进度。
- 原始脚本依次尝试主源、jsDelivr 的 `yuanyan3060/ArknightsGameResource@main/gamedata/story/`、同仓库 GitHub raw 地址。当前仅对 `http.ClientException` 切源，取消请求直接上抛；解析错误和超时不会自动换源。不要把取消误当作网络重试。
- PRTS 页面通过 MediaWiki `api.php` 的 `parse` 接口提取 `#datas_txt`。中文路径在构造 API 请求前先解码，避免将已有 `%` 再次编码成 `%25`。
- 原始文本响应须排除 HTML。原始脚本的 `sourceHash` 是响应字节的 SHA-256；从网页提取的脚本没有相同的字节来源，不能伪造该值。
- `prepare` 加载 `MediaCatalog` 并预加载静态依赖，结果中的 `warnings` 需要在入口展示；能打开播放器不代表离线包完整。

## 修改后的验证

目录、入口与页面状态改动优先运行：

```sh
flutter test test/story_player/data/story_repository_test.dart test/app/product_ui_test.dart test/app/archive_motion_test.dart test/tool/story_index_tool_test.dart test/app/story_fulltext_search_test.dart test/app/lore_extra_test.dart test/app/msr_music_test.dart test/app/terra_comic_test.dart
```

涉及人物入口或续播时，还需运行 `test/app/character_replay_test.dart` 和 `test/story_player/ui/playback_progress_widget_test.dart`。在窄屏与桌面宽度分别检查搜索、分类分页、空结果、播放失败后重试，以及播放器返回后的页面状态；不把历史截图作为当前布局的验收结果。

## 历史依据与边界

目录并非本地固定清单，上游条目和网页结构会变化。当前没有独立的目录版本迁移或后台增量同步协议；新增刷新能力时应明确主目录、玩法目录和现有共享缓存的更新策略。

历史定位入口：`80316d9` 引入玩法目录，`dd1d4bb` 引入章节分页，`ba4fbe0` 引入脚本回退源，`45ff49d` 修正 URL 编解码。已删除的早期总体设计可通过 `git show 2f26ce7^:docs/DESIGN.md` 查阅，但其结构和功能设想不能替代当前源码。

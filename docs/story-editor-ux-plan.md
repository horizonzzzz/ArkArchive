# 剧情编辑器体验问题解决方案（原创创作与官方派生场景）

> **文档目的与范围**：本文档针对「方舟档案室」剧情编辑器在两大核心真实场景——**场景一（从零创作完全原创剧情并发布成片）**与**场景二（基于官方剧情派生修改并发布成片）**——中暴露的全部 P0 与 P1 级链路断点，给出可落地的产品与技术改造方案。
>
> **诊断基线**：2026 年 12 月 19 日基于 `lib/story_editor/`、`lib/app/home/story_launcher.dart`、`lib/app/cache/cache_page.dart`、`lib/story_player/` 与 `assets/editor/material_index.json` 的静态源码走查与交叉复核。本文档与 [剧情编辑器](story-editor.md)、[素材语义索引](editor-material-semantics.md) 配套，不替代运行手册。
>
> **实施后复核**见[第六节](#六实施后复核与待办)。原矩阵保留立项时的优先级，后续修复和验收请对照复核结果。

---

## 一、改动规模分级标准与硬性约束

### 1.1 「小改动」与「大改动」划分标准

| 分级 | 代号 | 定义条件 | 典型特征与交付方式 |
| --- | --- | --- | --- |
| **小改动** | **S** | 涉及 1–3 个紧耦合文件；**不修改**持久化草稿 Schema、不改动渲染/视频底层管线、不重构跨工作区状态模型 | 回归范围明确，可按单项 PR 独立合入，优先止血 |
| **大改动** | **L** | 涉及多模块协作、新增数据流水线、改变核心交互契约（如 `fromScript` 拆镜策略、轨道拖拽落点、预览引擎音频/分支接口、视频多预设复用）或跨端布局重构 | 需先冻结数据/接口契约与兼容策略，配套完整单元测试与 Widget 测试分阶段合入 |

### 1.2 实施硬性约束

1. **品牌组件规范**：所有新增或修改的界面控件必须使用 `lib/app/theme/components/` 下的 `Ak*` 组件与 `lib/app/theme/tokens/` 设计 Token，禁止引入被禁用的 Material 交互控件。
2. **脚本与资源键不可变**：语义名、音频别名、分支上下文等增强展示仅用于编辑器界面，写回剧本的规范指令与 PRTS 资源键保持原样，确保导出的脚本完全兼容播放器。
3. **草稿向后兼容**：新增草稿元数据字段（如最近使用素材、软删除时间）必须提供安全默认值，旧版本草稿与导出 JSON 可无损读取。
4. **验证基线**：任何批次改动合入前必须通过 `flutter analyze --fatal-infos` 及对应 `test/story_editor/` 测试套件。

---

## 二、问题与方案全景矩阵

### 2.1 P0 级问题（阻断主线、静默丢数据或核心链路失效）

| 问题编号 | 适用场景 | 现状核心断点 | 对应方案 | 改动规模 | 计划批次 |
| --- | --- | --- | --- | --- | --- |
| **P0-1** | 双场景 | 检查器多选文本框仅回车提交，失焦即静默丢失改动 | [S-01](#s-01-检查器多选文本失焦提交修复p0-1) | **小改动 (S)** | Batch 1 |
| **P0-2** | 派生为主 | Raw 高级指令语法错或多条指令被静默吞掉，无任何报错 | [S-02](#s-02-raw-高级指令行内校验反馈与中文标题p0-2) | **小改动 (S)** | Batch 1 |
| **P0-3** | 派生 | 长剧情派生一句一镜过于碎片化；未缓存下载模态锁死且无取消、报错被吞 | [L-01](#l-01-官方派生按段拆镜异步队列与导入预览p0-3-p1-1) | **大改动 (L)** | Batch 2 |
| **P0-4** | 原创为主 | 添加指令弹窗无搜索且暴露原始 tag；宽屏指令行无快捷入口，句间插入全靠右键 | [S-04](#s-04-指令选择器搜索与最近使用p0-4a)、[S-05](#s-05-宽屏指令行悬停入口插入热区与桌面批量条p0-4b-p1-3) | **小改动 (S)** | Batch 1 |
| **P0-5a** | 双场景 | 舞台画布恒无声、不读用户播放设置、分支静默锁死第一项 | [L-02](#l-02-可信预览舞台架构有声分支切换单条试放与继承单一真源p0-5a-p1-6-p1-10) | **大改动 (L)** | Batch 2 |
| **P0-5b** | 双场景 | 全屏试播退出无法跳回当前出错指令，试播警告丢弃定位坐标 | [S-03](#s-03-全屏试播退出定位回传与警告跳转p0-5b) | **小改动 (S)** | Batch 1 |
| **P0-6a** | 原创为主 | 高频换表情每次重开全屏弹窗，缺少单步切换与最近使用 | [S-06](#s-06-检查器立绘表情内存步进与最近使用条p0-6a) | **小改动 (S)** | Batch 1 |
| **P0-6b** | 双场景 | 2,179 条音频零中文语义词导致检索盲区；本地素材无缩略图/重命名/原地替换 | [L-03](#l-03-素材语义补全资产可视化管理与全局批量替换p0-6b-p1-11) | **大改动 (L)** | Batch 2 |
| **P0-7a** | 双场景 | 剧本台无查找替换、不可见选项分支、批量粘贴无预览且全堆当前 1 镜 | [L-04](#l-04-剧本台写作与校对工作区重构p0-7a-p1-12) | **大改动 (L)** | Batch 2 |
| **P0-7b** | 双场景 | 轨道拖拽无视落点强插播放头后，占用列硬拒绝无文字说明 | [L-05](#l-05-编排台轨道交互语义与可视化重构p0-7b-p1-13) | **大改动 (L)** | Batch 2 |
| **P0-8** | 双场景 | 竖屏/卡片导出前无构图预览；`[Video]` 跳过/截断/缺素材警告全后置；分支预选无语境 | [S-13](#s-13-视频导出弹窗配置体验快修p0-8-分支语境-p1-8)、[L-06](#l-06-视频导出实时构图预览前置预检与多预设复用管线p0-8-p1-14) | **小改动 (S) + 大改动 (L)** | Batch 1 / 3 |

### 2.2 P1 级问题（显著拉低效率、破坏预期或跨端功能缺失）

| 问题编号 | 适用场景 | 现状核心断点 | 对应方案 | 改动规模 | 计划批次 |
| --- | --- | --- | --- | --- | --- |
| **P1-1** | 双场景 | 派生作品无标识/无法跳回原片；复制原创误标 `derivedFrom`；切 Tab 强关当前作品；无回收站；TXT 导入无结构预览 | [S-07](#s-07-作品派生溯源防误标与工作记忆p1-1)、[L-01](#l-01-官方派生按段拆镜异步队列与导入预览p0-3-p1-1) | **小改动 (S) + 大改动 (L)** | Batch 1 / 2 |
| **P1-2** | 双场景 | 导出菜单「纯脚本 .txt」与「台本 TXT」混淆；导出默认文件名固定易覆盖 | [S-08](#s-08-导出菜单受众分层与文件名防覆盖p1-2) | **小改动 (S)** | Batch 1 |
| **P1-3** | 双场景 | 桌面多选强依赖物理修饰键；桌面批量条删去复制/删除按钮 | [S-05](#s-05-宽屏指令行悬停入口插入热区与桌面批量条p0-4b-p1-3) | **小改动 (S)** | Batch 1 |
| **P1-4** | 派生为主 | 全局搜索截断 80 条、无键盘导航、命中强制踢回演出台；`Ctrl+K` 劫持输入框焦点；结构树切幕清空展开态 | [S-09](#s-09-全局搜索与结构树交互修正p1-4) | **小改动 (S)** | Batch 1 |
| **P1-5** | 双场景 | 检查器不显示 `validateIssues` 错误；预设写入的字段藏在折叠高级组；耦合字段未联动显隐；无说话人补全与 `{@nickname}` 入口；多选控件降级 | [S-10](#s-10-检查器校验联动字段显隐与对白辅助p1-5) | **小改动 (S)** | Batch 1 |
| **P1-6** | 派生为主 | 继承对象拖动落点受不可见 `_command` 影响、跳来源丢坐标、无虚线区分；舞台与继承条双套实现不一致 | [S-11](#s-11-跨分镜继承拖动落点与弹窗升级p1-6)、[L-02](#l-02-可信预览舞台架构有声分支切换单条试放与继承单一真源p0-5a-p1-6-p1-10) | **小改动 (S) + 大改动 (L)** | Batch 1 / 2 |
| **P1-7** | 双场景 | 舞台空格平移与全局空格播放冲突；故事板单击同时选中与预览易误触 | [S-12](#s-12-舞台空格冲突解耦与故事板单击去歧义p1-7) | **小改动 (S)** | Batch 1 |
| **P1-8** | 双场景 | 视频导出范围不显示幕/镜标题、不能调音量、节奏藏在高级区、切格式重置 CRF、空素材静默跳过 | [S-13](#s-13-视频导出弹窗配置体验快修p0-8-分支语境-p1-8) | **小改动 (S)** | Batch 1 |
| **P1-9** | 双场景 | 仅 CG 有离线提示，图片破图无重试，缺「仅显示已缓存」筛选 | [S-14](#s-14-素材选择器统一离线提示与已缓存筛选p1-9) | **小改动 (S)** | Batch 1 |
| **P1-10** | 原创为主 | 静态预览跳过一次性特效/瞬完 tween；改参数频繁全量重建且快照池仅 3 个；立绘/背景缺舞台缩放与多选对齐 | [L-02](#l-02-可信预览舞台架构有声分支切换单条试放与继承单一真源p0-5a-p1-6-p1-10) | **大改动 (L)** | Batch 2 |
| **P1-11** | 派生为主 | 无全局「批量替换素材」工具；素材箱记忆不持久化且缺音效/FX、演出台不可用 | [L-03](#l-03-素材语义补全资产可视化管理与全局批量替换p0-6b-p1-11) | **大改动 (L)** | Batch 2 |
| **P1-12** | 双场景 | 剧本台失焦即写盘无未保存护栏；切换工作区丢失筛选与勾选状态 | [L-04](#l-04-剧本台写作与校对工作区重构p0-7a-p1-12) | **大改动 (L)** | Batch 2 |
| **P1-13** | 双场景 | 「固化状态」黑箱写入十几条指令；横轴缺秒数且几十轨无纵向独立滚动；阻挡文案引擎化且 BGM 被截断无合并入口 | [L-05](#l-05-编排台轨道交互语义与可视化重构p0-7b-p1-13) | **大改动 (L)** | Batch 2 |
| **P1-14** | 双场景 | 双平台需完整重渲两遍；导出前无时长/体积/耗时预估；导出模态锁死不可最小化；失败重试重选路径 | [L-06](#l-06-视频导出实时构图预览前置预检与多预设复用管线p0-8-p1-14) | **大改动 (L)** | Batch 3 |
| **P1-15** | 派生为主 | 结构树在 `<1100px` 直接消失；移动端砍掉剧本台与工具栏搜索导致跨分镜批量改说话人不可达 | [L-07](#l-07-窄屏与移动端工作流补齐p1-15) | **大改动 (L)** | Batch 3 |

---

## 三、小改动详细方案（S 级｜Batch 1 优先落地）

> 本节共 14 项独立小改动，均不涉及草稿 Schema 破坏或渲染引擎重写，可按模块并行开发并逐项合入。

### S-01 检查器多选文本失焦提交修复（P0-1）
- **现状证据**：`lib/story_editor/panels/editor_inspector.dart:389-399` 中 `_buildMultiField` 对非开关/非下拉字段仅绑定 `onFieldSubmitted`。用户在多选态输入后点击其他区域，值未提交且无提示。
- **改造方案**：
  1. 在 `_buildMultiField` 为文本字段挂载受控 `TextEditingController`（或在独立小组件 `_MultiTextField` 中维护 `FocusNode` 与 `initialValue`）。
  2. 监听 `FocusNode` 失焦事件：当 `controller.text != initialValue`（且若原先为 `mixed` 状态时 `controller.text.isNotEmpty`），失焦时自动触发 `widget.onUpdateMany(idxSet, {field.key: controller.text})`；同步保留 `onFieldSubmitted` 回车即刻提交。
  3. 对 `mixed` 状态将占位提示改为「多个值（输入并失焦或回车统一写入）」，提交后弹出轻量状态反馈（如检查器顶部短暂显示「已统一更新 N 条指令」）。
  4. 同文件将多选模式中数字滑杆（时长、透明度、音量）与多行台词框复用单选 `_field` 的控件分支，避免多选时全部降级为单行文本（同步解决部分 P1-5）。
- **涉及文件**：`lib/story_editor/panels/editor_inspector.dart`。
- **验收标准**见 `story_editor_inspector_test.dart` 与 `story_editor_selection_test.dart`。失焦和回车只提交一次。触屏输入后直接切换工作区、分镜、选择集或返回作品列表，原选中指令应保留新值，其他分镜不变。导出前也要提交待编辑值。

### S-02 Raw 高级指令行内校验反馈与中文标题（P0-2）
- **现状证据**：`lib/story_editor/panels/editor_inspector.dart:410-440` 中 Raw 编辑框捕获 `FormatException` 后空处理，且 `parsed.length != 1` 时静默 `return`；标题回退只写死 `'高级指令'`，未复用 `editor_project.dart:1333-1339` 已有的 `rawTagNames`。
- **改造方案**：
  1. 标题改为 `definition?.$1 ?? rawTagNames[current.tag] ?? '高级指令（${current.tag}）'`。
  2. 在 `_EditorInspectorState` 增加 `_rawError` 与 `_rawSynced` 状态字段：
     - `StoryScript.parse(source)` 抛出 `FormatException` 时，提取 `e.message` 写入 `InputDecoration.errorText`（例如「格式未生效：第 1 行指令缺少 ]」）。
     - `parsed.length == 0` 提示「内容为空，未覆盖原指令」；`parsed.length > 1` 提示「检测到 ${parsed.length} 条指令，此处仅允许单条指令，未覆盖原指令」。
     - `parsed.length == 1` 提交 `widget.onReplaceSource(...)` 后清空 `_rawError` 并显示绿/中性状态文案「语法有效，已同步」。
  3. 仅当用户切换到另一条指令或 `formVersion` 变化时重置 `_rawError`，并在表单顶部对 `rawTagNames` 中的高频指令（如 `showitem`、`sticker`、`interlude`）提供「复制示例参数」辅助说明。
  4. 在多选 `_sharedCommonFields`（`editor_inspector.dart:290`）检测到同 tag 但混入 Raw 指令时，将提示从「所选指令类型不同」改为「已选 N 条指令中包含 M 条原始指令，仅结构化指令支持批量编辑」。
- **涉及文件**：`lib/story_editor/panels/editor_inspector.dart`。
- **验收标准**：`test/story_editor/story_editor_inspector_test.dart` 覆盖语法错误、粘贴两行文本、修正恢复合法三种状态的 `errorText` 与提交行为。

### S-03 全屏试播退出定位回传与警告跳转（P0-5b）
- **现状证据**：`lib/story_editor/story_editor_page.dart:1032-1210` 中 `_preview()` 的弹窗 `Navigator.pop(dialog)` 无返回值；警告按钮使用 `EditorIssue(issue)`（`:1186-1187`）丢失了 `compiled.locations` 里的 `(sceneIndex, beatIndex, commandIndex)`。
- **改造方案**：
  1. 将试播弹窗返回值改为 `int?`（对应 `stage.engine.cursor`）。在控制栏增加两项操作：
     - 主操作按钮「退出并定位到当前指令」（`Navigator.pop(dialog, currentCursor)`）；
     - 常规关闭按钮「仅关闭」（`Navigator.pop(dialog, null)`），同时控制栏实时显示当前播放到的 `第 X 幕 / 第 Y 镜` 与进度 `cursor / end`、补齐「上一句」「倍速」「静音」控件。
  2. `_preview()` 收到非空 `returnedCursor` 后，通过 `compiled.locations` 反查对应的 `(sceneIndex, beatIndex, commandIndex)` 并调用 `_navigateTo(...)` 精准定位。
  3. 扩展 `PreparedStage` 或 `StoryEngine` 警告结构，保留产生警告时的脚本索引 `commandIndex`；`_preview()` 构造 `EditorIssue` 时通过 `compiled.locations` 填入 `sceneIndex/beatIndex/commandIndex`，使 `_issues(...)` 弹窗中的「跳转」按钮自动生效。
- **涉及文件**：`lib/story_editor/story_editor_page.dart`、`lib/story_editor/preview/editor_preview.dart`。
- **验收标准**：`test/story_editor/story_editor_preview_test.dart` 验证试播推进若干条后点「退出并定位」能把选中项切换到对应幕/分镜/指令；试播警告列表呈现可点击的跳转入口。

### S-04 指令选择器搜索与最近使用（P0-4a）
- **现状证据**：`lib/story_editor/story_editor_page.dart:853-920` 中 `_showCommandChooser` 是静态长列表，无输入框、无最近使用，且把原始 `entry.key` 作为副标题。
- **改造方案**：
  1. 在 `AkDialog` 顶部置入自动聚焦的 `AkSearch` 输入框，支持按中文名称、原始 tag、简短中文描述与拼音首字母过滤（支持键盘 `↑`/`↓` 切换高亮项、`Enter` 直接插入选中项、`Esc` 关闭）。
  2. 在会话状态中维护长度上限 8 的 `_recentCommandTags` 列表，弹窗无搜索词时置顶「最近使用」分区（横向 `AkChip` 快捷插入）。
  3. 为 `editorFields` 每种指令补充一句 8–16 字的创作者中文说明（例如 `charslot` →「在左/中/右位置显示或更新立绘」），替代副标题裸露的原始英文 tag（原始 tag 仅在悬停 tooltip 或搜索匹配时保留）。
- **涉及文件**：`lib/story_editor/story_editor_page.dart`、`lib/story_editor/project/editor_project.dart`。
- **验收标准**：`test/story_editor/story_editor_ui_test.dart` 验证输入关键词过滤、回车确认插入及最近使用置顶。

### S-05 宽屏指令行悬停入口、插入热区与桌面批量条（P0-4b, P1-3）
- **现状证据**：`lib/story_editor/workspaces/story_editor_page_widgets.dart:1469-1490` 宽屏置 `trailing: null`；`story_editor_page_command_selection.dart:46` 多选仅依赖 `HardwareKeyboard` 修饰键；`widgets:894` 桌面端 `_batchBar` 仅留批量改说话人。
- **改造方案**：
  1. 宽屏指令行增加悬停/选中态显现的轻量行尾操作区：`+`（直达 `_insertCommand(i)` 在此之后插入）与 `⋯`（打开与右键完全一致的菜单），不再强迫依赖右键发现。
  2. 每行左侧在「悬停或已进入多选态」时显示 `AkCheckbox`，允许纯鼠标勾选多条指令；保留 `Shift` 连选与 `Ctrl/⌘` 增减。
  3. 桌面端 `_batchBar` 补全「复制」「创建副本」「删除」「取消多选」4 个按钮，直接复用 `_handleCommandContextAction`；并附一句提示「跨分镜批量改台词请使用剧本台」及快捷跳转按钮。
  4. 针对非连续多选的「创建副本」（`command_selection.dart:189-201`），改为在每条选中项各自之后插入副本，避免分散指令被揉成一团。
- **涉及文件**：`lib/story_editor/workspaces/story_editor_page_widgets.dart`、`lib/story_editor/workspaces/story_editor_page_command_selection.dart`。
- **验收标准**：`test/story_editor/story_editor_selection_test.dart`、`test/story_editor/story_editor_context_menu_test.dart` 覆盖纯鼠标勾选多选、批量条删除/复制及宽屏悬停插入。

### S-06 检查器立绘表情内存步进与最近使用条（P0-6a）
- **现状证据**：`lib/story_editor/panels/editor_inspector.dart:1375-1530` 选立绘每次必须弹全屏 `EditorMaterialPicker`；但 `editor_material_groups.dart:167` 的 `_variants` 差分顺序表已在内存中。
- **改造方案**：
  1. 在检查器 `FieldType.character` 媒体卡片的操作区（与「更换」「清除」并排）增加「上一表情」「下一表情」两个 `AkIconButton` 及当前序号标注（如 `3 / 15`）。
  2. 点击步进时直接读取当前角色当前形象在 `EditorMaterialIndex` 中的差分序列，零网络阻塞切换规范键并同步预览。
  3. 在 `EditorMaterialPicker` 一级列表顶部增加「最近使用」横排（会话级最多 12 项，按素材类型隔离），并增加「连续选择」开关（开启后选中背景/立绘/BGM 不自动关闭弹窗，按 `Esc` 或「完成」退出，避免单镜连配 3 类素材反复开关弹窗）。
- **涉及文件**：`lib/story_editor/panels/editor_inspector.dart`、`lib/story_editor/panels/editor_materials.dart`、`lib/story_editor/project/editor_material_groups.dart`。
- **验收标准**：`test/story_editor/editor_material_picker_test.dart`、`test/story_editor/story_editor_inspector_test.dart` 验证表情前后步进边界循环与最近使用列表更新。

### S-07 作品派生溯源、防误标与工作记忆（P1-1）
- **现状证据**：`story_editor_page.dart:1248-1263` `_duplicateProject` 无条件写 `derivedFrom: original.derivedFrom ?? original.id`；作品列表不展示 `derivedFrom`；`story_editor_page.dart:230-239` 切走 Tab 立即 `_project = null`；删除无回收站。
- **改造方案**：
  1. `_duplicateProject` 改为 `derivedFrom: original.derivedFrom`（仅派生作品的副本继承来源，原创作品副本保持 `null`）。
  2. 作品列表项（`_worksState`）增加「原创 / 派生」`AkTag`；当 `derivedFrom != null` 时副标题显示派生来源剧情名，并在卡片操作菜单增加「在剧情馆查看原剧情」回调，透传至 `StoryLauncher` 打开对应条目。
  3. 在编辑器偏好中持久化 `lastOpenedProjectId`：切走底部导航 Tab 时仍执行 `commit + flush` 保证数据落盘，但切回「创作」Tab 时若该作品仍存在则直接恢复上次编辑态，顶栏保留「我的作品」返回列表。
  4. 为作品草稿增加轻量软删除机制（`deletedAt` 时间戳字段，默认 `null`）：删除操作移入作品列表底部的「最近删除（保留 30 天）」折叠区，支持一键恢复或彻底清除，加载列表时自动清理超期项。
  5. 空态下隐藏无意义的「查看作品」按钮；「体验三镜示例」以 `save: false` 临时态打开，仅在用户发生首次修改或手动保存时落盘。
- **涉及文件**：`lib/story_editor/story_editor_page.dart`、`lib/story_editor/workspaces/story_editor_project_flows.dart`、`lib/story_editor/project/editor_project.dart`、`lib/app/home/story_launcher.dart`。
- **验收标准**：`test/story_editor/story_editor_test.dart` 验证复制原创作品 `derivedFrom == null`、软删除恢复及切页记忆作品 ID。

### S-08 导出菜单受众分层与文件名防覆盖（P1-2）
- **现状证据**：`lib/story_editor/workspaces/story_editor_project_flows.dart:241-339` 中 7 个导出项平铺，「导出纯脚本 .txt」与「台本 TXT」难以分辨；`editor_platform_io.dart:280-300` 文件名固定无时间戳。
- **改造方案**：
  1. 导出弹窗分为两个清晰分组：
     - **发布与分享**：导出视频（MP4/WebM）、导出作品包（`.json`，附副标题「分享给已安装方舟档案室的朋友或跨设备迁移」）、导出阅读台本（`.txt`，附副标题「纯对白文稿，适合阅读与校对」）。
     - **数据与高级格式**：导出指令源码（`.txt`，原「纯脚本」，附副标题「原版引擎指令格式，用于重新导入编辑器」）、导出对白表（`.csv`）、导出字幕文件（`.srt`）。
  2. 默认导出文件名统一追加本地时间戳后缀，格式为 `<安全标题>_YYYYMMDD-HHmm.<ext>`，避免重复导出覆盖上一版本。
- **涉及文件**：`lib/story_editor/workspaces/story_editor_project_flows.dart`、`lib/story_editor/platform/editor_platform_io.dart`、`lib/story_editor/platform/editor_platform_web.dart`。
- **验收标准**：`test/story_editor/story_editor_script_export_test.dart`、`test/story_editor/story_editor_platform_io_test.dart` 验证导出文件名时间戳格式与菜单分组文案。

### S-09 全局搜索与结构树交互修正（P1-4）
- **现状证据**：`lib/story_editor/panels/editor_structure.dart:103` 搜索硬截断 80 条；`story_editor_page.dart:608` 搜索跳转强传 `workspace: _EditorWorkspace.stage`；`story_editor_page.dart:1541` `Ctrl+K` 不检查 `focusInTextField()`；`editor_structure.dart:156-162` 切幕执行 `_expansion.clear()`。
- **改造方案**：
  1. `searchProjectContent` 返回 `{hits, totalCount, truncated}`，上限提升至 200 并明确显示「显示前 200 条 / 共 N 处匹配」，支持输入前缀过滤（如 `说话人:`、`tag:`、`备注:`）及 150ms 防抖。
  2. 全局搜索弹窗支持键盘 `↑`/`↓` 选择与 `Enter` 跳转；跳转时默认保留当前 `_workspace`（仅当处于移动端轻列表或目标工作区不可展示该指令时才切到演出台，并弹 toast 提示）。
  3. `_CommandPaletteIntent` 增加 `focusInTextField()` 拦截，同时在命令面板内按当前分镜/选中态动态置灰或隐藏不可用条目。
  4. `EditorStructureTree.didUpdateWidget` 仅在 `project.id` 变更时清空 `_expansion`；切换 `activeScene` 时只保证新幕展开，保留其余幕的折叠状态；幕节点拖拽接收支持按垂直位置计算精确 `beatIndex` 插入线，分镜行副行显示截断备注摘要（放宽上限至 200 字）。
- **涉及文件**：`lib/story_editor/panels/editor_structure.dart`、`lib/story_editor/story_editor_page.dart`、`lib/story_editor/workspaces/story_editor_page_navigation.dart`。
- **验收标准**：`test/story_editor/story_editor_navigation_test.dart` 覆盖保留工作区跳转、切幕不丢失展开态、搜索总数返回与输入框内 `Ctrl+K` 不误触。

### S-10 检查器校验联动、字段显隐与对白辅助（P1-5）
- **现状证据**：`editor_inspector.dart` 全文未消费 `validateIssues`；点击 `charslot` 震动/顶部黑化预设写入的字段默认被 `_advancedExpanded = false` 折叠；`afrom/ato`、`blocker`、`focusout` 耦合字段无联动显隐；`dialogue` 说话人无补全、`{@nickname}` 零入口。
- **改造方案**：
  1. 向 `EditorInspector` 传入当前指令关联的 `List<EditorIssue>`（由 `validateIssues` 预计算并按 `(scene, beat, command)` 索引），在对应字段下方渲染 `AkNotice` / 行内错误文案（覆盖 `afrom/ato` 成对、`bend > 0`、`warp` 目标不存在、`decision` 超 4 项等规则）。
  2. 点击任一预设芯片后，若预设修改了归属 `_FieldGroup.advanced` 的字段，自动置 `_advancedExpanded = true`；同步将 `power`/`times`/`bstart`/`bend` 提升至非折叠分组。
  3. 补齐条件显隐：`blocker` 仅当类型为 `slider`/`verticalslider` 时显示 `inverse`/`afrom`；`focusout` 仅当 `type == 'cgitem'` 时显示 `id`；`charslot` 的 `afrom/ato` 合并为「透明度渐变」开关 + 起点/终点双滑杆，避免只填一半触发校验报错。
  4. 对白表单在说话人输入框下方渲染「本作品常用说话人」前 6 个快捷 `AkChip`（按出现频次排序，点击一键填入）；台词输入框操作栏增加「插入博士代称 `{@nickname}`」按钮并附说明「播放时自动替换为玩家昵称」。
  5. 「重置整条指令参数」改为点击后先触发撤销友好的 toast「已重置参数 · [撤销]」或轻确认气泡；`curtain` 8 方向改 3×3 方位小按钮组，`camerashake` 增加「持续震动」开关替代手动输入负数时长。
- **涉及文件**：`lib/story_editor/panels/editor_inspector.dart`、`lib/story_editor/story_editor_page.dart`、`lib/story_editor/project/editor_project.dart`。
- **验收标准**：`test/story_editor/story_editor_inspector_test.dart` 覆盖行内校验展示、预设自动展开、条件字段显隐、说话人快捷芯片与 `{@nickname}` 插入。

### S-11 跨分镜继承拖动落点与弹窗升级（P1-6）
- **现状证据**：`lib/story_editor/workspaces/story_editor_page_project_editing.dart:84-105` 中 `_overrideInheritedStage` 在 `_command < 0` 时把覆盖指令插在分镜末尾，可能被分镜内已有指令顺序干扰；选「跳转来源」会直接丢弃拖动产生的新坐标 `req.values`。
- **改造方案**：
  1. 当 `_command < 0` 时，覆盖指令落点改为「本分镜内首条与该对象同轨指令之前（若无则插在分镜第 0 位，即对白出现之前）」，确保插入后本分镜从开头即生效，并在撤销描述中注明插入位置。
  2. 继承拖动弹窗升级为三选一：
     - 「在当前分镜插入覆盖（推荐）」；
     - 「带着新坐标修改来源指令」（直接用 `req.values` 更新源指令并跳转定位，且支持一键撤销）；
     - 「仅跳转到来源指令（放弃本次拖动）」。
  3. `EditorStage` 中对所有 `handle.inherited == true` 的对象统一渲染虚线轮廓 + 来源角标（例如「继承 · 第 2 幕/第 3 镜」）；对象列表点击继承项改为先选中并展示行内「跳转来源 / 插入覆盖」按钮，不再直接弹强阻断弹窗。
- **涉及文件**：`lib/story_editor/workspaces/story_editor_page_project_editing.dart`、`lib/story_editor/workspaces/editor_stage.dart`。
- **验收标准**：`test/story_editor/story_editor_stage_test.dart` 验证未选中指令时继承覆盖的落点正确性以及「带新坐标改来源」的数据写回。

### S-12 舞台空格冲突解耦与故事板单击去歧义（P1-7）
- **现状证据**：`editor_stage.dart:942-947` 空格触发平移，与 `story_editor_page.dart:1555` 全局空格播放/暂停冲突；`editor_board.dart:1157-1159` 卡片单击同时触发选中与预览。
- **改造方案**：
  1. 舞台画布平移手势统一改为「鼠标中键拖拽」或「按住 `H` 键拖拽」，将空格键完整交还给全局播放/暂停（舞台提示气泡与快捷键文案同步更新）。
  2. 故事板桌面卡片交互解耦为：单击 = 选中分镜并同步播放头（不触发自动试播）；双击 = 进入演出台；卡片悬停右上角提供显式小播放按钮用于单镜快速预览，卡片底部标注「双击进入演出台」。
- **涉及文件**：`lib/story_editor/workspaces/editor_stage.dart`、`lib/story_editor/workspaces/editor_board.dart`。
- **验收标准**：`test/story_editor/story_editor_stage_test.dart`、`test/story_editor/story_editor_board_test.dart` 覆盖快捷键解耦与故事板单击/双击行为。

### S-13 视频导出弹窗配置体验快修（P0-8 分支语境, P1-8）
- **现状证据**：`video_export_dialog.dart:537-568` 范围不显示幕/镜名、切格式硬重置 CRF、分支预选仅列「分支 N（第 X 行）」、无音量控件、打字机/停顿藏在高级区；`video_export_backend_io.dart:902` 空音频字节静默跳过。
- **改造方案**：
  1. **分支语境补齐**：`_buildDecisionRow` 改为展示「所属幕名 · 分支前最后一句台词摘要（≤20 字）」替代行号；当分支数超过 10 处时按幕分组折叠；提供「重置默认路线」按钮与选项停留时长 `choiceHoldSeconds`（0.5–3.0s）滑杆。
  2. **范围与参数透明化**：导出范围三段选旁实时标注实际幕名/分镜标题（例如「当前幕：第 2 幕 · 切尔诺伯格」）；60fps 选项旁标注「渲染耗时约 ×2」；切换 MP4/WebM 时仅在当前 CRF 明显越出目标编码器合理区间时才调整并提示，不覆盖预设定制值。
  3. **独立导出音量与节奏档位**：配置页增加独立的总音量 / BGM / 音效三条滑杆（初值继承自播放设置，修改不影响全局播放偏好）；将打字机速度与句末停顿从「高级」提为一级控件，提供「舒缓（60ms / 2.5s）· 标准（40ms / 1.8s）· 紧凑（25ms / 1.2s）」三档快速切换。
  4. **补齐空素材告警与完成态预览**：`video_export_backend_io.dart:902` 当 `rawBytes.isEmpty` 时记录明确警告写入 `warnings`；桌面完成态增加「使用系统播放器打开成片」按钮；FFmpeg 安装失败折叠原始 stderr，给出中文排障建议与重试按钮。
- **涉及文件**：`lib/story_editor/export_video/video_export_dialog.dart`、`lib/story_editor/export_video/video_export_config.dart`、`lib/story_editor/export_video/video_export_backend_io.dart`。
- **验收标准**：`test/story_editor/story_editor_video_export_test.dart` 覆盖分支语境文案、切格式保留 CRF、独立导出音量传参及空素材告警记录。

### S-14 素材选择器统一离线提示与已缓存筛选（P1-9）
- **现状证据**：`editor_materials.dart:553` 仅 CG 显示离线条；`editor_material_cards.dart:141,149` 缩略图失败变破图且无重试；`editor_preview.dart:179` 已有 `mediaUnavailable` 判定未接入选择器。
- **改造方案**：
  1. 当背景/立绘/音频后台目录刷新失败或处于离线状态时，统一在弹窗顶部展示非阻断 `AkNotice`（「当前处于离线模式：仅可预览和试听已缓存素材」）。
  2. 在分类栏旁增加「仅显示已缓存」筛选开关，直接消费 `EditorPreviewResources` 的缓存可用性判定过滤列表。
  3. `EditorMaterialThumbnail` 加载失败时将破图图标替换为带「未缓存/加载失败，点击重试」的占位块，音频试听失败时在行内提供重试按钮。
- **涉及文件**：`lib/story_editor/panels/editor_materials.dart`、`lib/story_editor/panels/editor_material_cards.dart`、`lib/story_editor/preview/editor_preview.dart`。
- **验收标准**：`test/story_editor/editor_material_picker_test.dart`、`test/story_editor/editor_material_preview_test.dart` 覆盖离线横幅展示、已缓存筛选与缩略图点击重试。

---

## 四、大改动详细方案（L 级｜Batch 2–3 专项重构）

> 本节共 7 项中大型架构或交互重构方案，每一项均影响多个模块或既有数据/交互契约，需要单独评审并配备回归测试。

### L-01 官方派生按段拆镜、异步队列与导入预览（P0-3, P1-1）
- **对应断点**：官方长剧情派生「一句一镜 + 30 镜强分幕」导致数百碎片难以整段魔改；未缓存派生全屏模态锁死不可取消；`.txt` 剧本导入无结构预览直接落盘。
- **架构与交互设计**：
  1. **`EditorProject.fromScript` 支持双拆分策略**（`ScriptSplitMode.paragraph` 与 `ScriptSplitMode.sentence`）：
     - **按段合并模式（默认推荐）**：仅在场景切换（`background`/`image` 变更）、全黑幕转场（`blocker a=1`）、`label`/`decision` 节点，或连续对白达到阈值（如 6–8 句）时切分新分镜；单幕上限放宽至 60 镜，避免人为把一段完整对话硬劈成两幕。
     - **按句精细模式（保留兼容）**：维持现有每句一镜逻辑，供需要逐句精细对轨的高级用户选用。
     - 幕副标题在无 `label` 时，优先调用 `EditorMaterialIndex.describe(FieldType.background, bgKey).label` 获取中文场景名，避免出现 `第 3 幕 · bg_act5side`。
  2. **派生下载接入现有后台缓存任务队列**：
     - 改造 `StoryLauncher._deriveEntry`（`lib/app/home/story_launcher.dart:1501-1558`）：当目标剧情未缓存时，不再使用 `ModalBarrier(dismissible: false)` 全屏阻塞，而是复用 `_cacheEntry` 的后台任务队列（已有进度、取消与重试能力），在任务对象上附加 `deriveOnComplete: true` 标记。
     - 用户点击「派生到创作」后立即弹出带进度的可取消状态条，期间仍可正常浏览应用；缓存完成自动弹出「《剧情名》已就绪 · [立即打开编辑]」或直接进入编辑器。若该条目已在缓存队列中，弹出明确提示「该剧情正在缓存（已完成 X%），完成后可派生」并允许勾选「完成后自动打开派生」。
     - `catch` 分支显式区分网络异常、磁盘写入异常与脚本解析异常，输出可读错误原因与一键重试按钮。
  3. **剧本导入预览对话框升级**：
     - `EditorScriptImportDialog`（`lib/story_editor/panels/editor_import.dart`）增加拆分模式切换（按段 / 按句），确认前渲染前 3 幕的「幕名 → 分镜列表预览」及未识别为结构化指令的 Raw 指令数量统计。
     - 默认以未落盘草稿打开或确认后显式创建，避免导入格式不符时污染作品列表。
- **涉及文件**：`lib/story_editor/project/editor_project.dart`、`lib/app/home/story_launcher.dart`、`lib/app/cache/cache_page.dart`、`lib/story_editor/panels/editor_import.dart`。
- **迁移与风险**：现有 `test/story_editor/story_editor_test.dart` 与 `story_editor_import_test.dart` 中断言 `fromScript` 精确分镜数的用例需按 `ScriptSplitMode` 拆分覆盖，确保两种模式均受测试保护。

### L-02 可信预览舞台架构：有声、分支切换、单条试放与继承单一真源（P0-5a, P1-6, P1-10）
- **对应断点**：舞台画布完全无声且无视播放设置；分支剧情静态预览静默锁死第一项；一次性特效与 tween 在静止态不可验证；改小参数高频全量重建；舞台与继承条存在两套继承推导逻辑。
- **架构与交互设计**：
  1. **预览引擎接入用户设置与播放态音频**：
     - 给 `EditorStage` 传入 `PlaybackSettings`，`resources.prepare(...)` 透传 `settings` 并在 `widget.playing == true` 时启用 `audible: true`（静止态仍保持 `audible: false` 避免反复发声）。确保博士称呼 `{@nickname}`、打字速度、音量比例与试播/正式播放器完全一致。
  2. **显式分支预览控制器**：
     - 复用 `StoryEngine` 已有的 `choiceOverrides`（`story_engine.dart:1547-1553`），在 `EditorStage` 状态栏增加「分支路线」选择器：自动扫描当前分镜之前的所有 `decision` 节点，列出可选路线并按 `(project.id, scene, beat)` 记忆选择。
     - 切分支后重放舞台并同步标记被 `predicate` 门控跳过的指令（在指令列表与对象列表置灰并附「当前分支不执行」角标），消除在错误分支上盲改脚本的风险。
  3. **单条演出即时试放（Micro-Play）**：
     - 当选中 `effect`/`bgeffect`/`backgroundtween`/`imagetween`/`camerashake`/`curtain`/`blocker` 等动态指令时，舞台悬浮栏显示「试放本条动态」按钮：临时开启 16ms 帧驱动，从该指令执行前状态单步播放该指令完整动画（不走 `_rebuilding` 跳过分支），播完自动回归静止预览态。
  4. **降低重放开销与继承逻辑统一**：
     - 扩展 `_syncVisualEdit` 白名单至对象实例级数值字段（含透明度、缩放、色罩透明度），并将 `_stageSnapshots` 缓存池上限由 3 提升至 8。
     - 抽出共享纯函数 `resolveInheritedStageObjects(project, scene, beat)`，由 `EditorStage._handles()` 与 `story_editor_page_navigation.dart` 的 `_timelineInheritance()` 共同调用，彻底消除两处继承展示不一致的问题。
- **涉及文件**：`lib/story_editor/workspaces/editor_stage.dart`、`lib/story_editor/preview/editor_preview.dart`、`lib/story_editor/workspaces/story_editor_page_navigation.dart`、`lib/story_player/runtime/story_engine.dart`。
- **风险控制**：单条试放必须严格在切换分镜/切工作区/dispose 时释放临时 Ticker 与音频输出，防止后台残留音效。

### L-03 素材语义补全、资产可视化管理与全局批量替换（P0-6b, P1-11）
- **对应断点**：2,179 条音频无中文场景/情绪别名导致搜索不可用；本地素材管理仅纯文字且不能重命名或原地替换；派生场景无法一键全篇替换某角色或 BGM；素材箱仅限编排台且会话重启丢失。
- **架构与交互设计**：
  1. **音频语义索引数据补全（零运行时解析改造成本）**：
     - 在 `tool/editor_materials/` 增加音频语义标注表 `tool/data/editor_audio.json`（与 `editor_scenes.json` 同构），先按官方脚本高频前 300 条 BGM 与全部通用音效（`d_gen_*`、`p_imp_*` 等）整理客观中文分类（如「战斗·紧张」「日常·舒缓」「环境·机械」「动作·打击」）与标准中文别名（如「开门」「脚步」「心跳」「警报」「雨声」），构建写入 `assets/editor/material_index.json` 的 `audio` 节点。
     - 因 `MaterialMetadata.fromJson` 与 `searchText` 已支持 `label`/`category`/`aliases`，补全数据后搜索、分类与检查器语义回显自动生效；同步在音频选择器增加「按出处活动分组」与分页直跳。
  2. **本地素材管理器全面升级**：
     - 重构 `_assets` 弹窗（`story_editor_page_widgets.dart:287-430`）：图片行内嵌 `EditorMaterialThumbnail` 缩略图，音频行内嵌试听按钮；支持原地「重命名」（修改 `EditorAsset.name`，不改变 `key`）、「替换文件」（上传新文件并自动将全作品所有引用从旧 key 迁移至新 key，再删除旧资产）与「导出单个素材」。
     - 顶部展示「已用 X MiB / 96 MiB 作品上限」进度条；上传前执行剩余配额预检，超出时在上传瞬间明确拦截而非等到导出打包失败。
  3. **全局「批量替换素材」工具**：
     - 在作品操作菜单新增「批量替换素材」向导：列出当前作品已引用的全部立绘、背景、CG、BGM、音效及其引用次数（复用 `_assetUsage` 与 `_scan` 扫描能力），选中旧素材并挑选新素材后，预览受影响的幕/分镜/指令数，确认后一次事务写入撤销栈（支持立绘按基础键整体替换，自动保留原差分序号或回退默认表情）。
  4. **素材箱跨工作区与草稿级持久化**：
     - 将 `TimelineMaterialBox` 扩展支持音效与 FX，将「本作品常用素材」持久化到草稿元数据，并在演出台检查器下方提供可折叠的同款快速素材条。
- **涉及文件**：`tool/editor_materials/`、`tool/data/editor_audio.json`、`assets/editor/material_index.json`、`lib/story_editor/workspaces/story_editor_page_widgets.dart`、`lib/story_editor/workspaces/story_editor_project_flows.dart`、`lib/story_editor/timeline/editor_timeline_materials.dart`。
- **约束核查**：音频中文命名与别名必须遵循 [素材语义索引](editor-material-semantics.md) 的客观原则，未核实曲目仅提供官方出处篇章与客观音效类型，禁止臆测曲名。

### L-04 剧本台写作与校对工作区重构（P0-7a, P1-12）
- **对应断点**：剧本台仅支持基础单元格改字和批量改说话人，缺少查找替换、分支可视化、粘贴成镜策略、未保存保护，且切工作区丢失全部筛选与勾选态。
- **架构与交互设计**：
  1. **全作品查找与替换**：
     - 在剧本台搜索框旁增加「替换」展开条，支持作用域（整部作品 / 当前幕）、目标字段（台词 / 说话人 / 全部）、命中计数（`第 k / N 处`）、上一处/下一处跳转、「替换当前」与「预览并全部替换」，批量替换合并为单步撤销记录。
  2. **多行粘贴预览与自动成镜策略**：
     - 重构 `_pasteDialogues`（`lib/story_editor/workspaces/editor_script.dart:118-167`）：对话框改为上下或左右双区，实时预览解析后的表格（高亮空说话人自动继承的行与格式异常行）。
     - 底部提供 4 种成镜策略选择：「全部追加至当前分镜」「按空行自动拆分为多个分镜（推荐）」「每 N 句自动成镜」「按 `【分镜名】` 标记成镜」。导入后不再静默强制开启「仅当前幕」，改为顶部提示条给出「仅看本次导入」快捷切换。
  3. **分支与结构行可见性**：
     - 扩展 `collectScriptRows`（或新增 `collectScriptTableEntries`）纳入只读结构提示行：`decision`（展示分支选项列表）、`predicate`（展示「分支条件：选项 X」或「分支汇合」）、`label` 与分镜切换分割条。让作者在剧本台就能读懂分支走向，点击结构行可直接跳转至演出台编辑该指令。
  4. **状态保活与提交护栏**：
     - 将剧本台的搜索词、仅当前幕开关、选中集合提升至 `_StoryEditorPageState`（或通过 `PageStorage` / `IndexedStack` 保活），切换至编排台或演出台再切回时保留上下文。
     - 单元格编辑改为显式提交或提供清晰撤销反馈：失焦自动提交前若内容有变更，统一记入作品撤销栈并在剧本台顶栏提供独立可见的撤销提示，避免误点造成不可察觉的改写。
- **涉及文件**：`lib/story_editor/workspaces/editor_script.dart`、`lib/story_editor/project/editor_project.dart`、`lib/story_editor/story_editor_page.dart`。
- **验收标准**：`test/story_editor/story_editor_script_table_test.dart` 覆盖查找替换、空行自动成镜、分支分割行显示及切工作区状态保持。

### L-05 编排台轨道交互语义与可视化重构（P0-7b, P1-13）
- **对应断点**：拖拽素材到轨道强制插在播放头后而非指针落点；占用列红屏无解释；「固化状态」一次黑箱写入十几条指令；横轴无时间感、纵轴无独立滚动；阻挡提示全为引擎术语且切断的 BGM 无合并路径。
- **架构与交互设计**：
  1. **拖拽按指针落点定位（Drop-at-Cursor）与三态处理**：
     - 改造 `editor_timeline_view.dart:1062-1091` 的 `DragTarget`：通过指针水平偏移 `_columnAt(localOffset.dx)` 计算真实目标列 `dropColumn`，并把高亮插入线实时绘制在 `dropColumn` 处（而非 `widget.playhead + 1`）。
     - `dropColumn` 为空列 → 直接在该列插入素材指令；
     - `dropColumn` 已有片段 → 接受拖放并弹出轻量上下文菜单：「替换该片段素材（保留原位置与过渡）」「在此列插入状态更新」「追加至当前片段之后」，彻底消灭不明原因的整轨红屏拒绝。
     - 同时开放立绘轨（左/中/右）直接拖放接收，拖入自动生成对应槽位的 `charslot` 指令。
  2. **「固化状态」透明化预览**：
     - `timeline.freeze(playhead)` 已是纯函数，点击「固化状态」后先弹出 `AkDialog` 清单，按类别列出将要写入的清除指令与重建指令（每条可勾选/取消，并标注对循环音效/BGM 重新起播的影响），确认后再一次性写入撤销栈，并在轨道标尺落点绘制固化标记图标。
  3. **时间感知与多轨可读性**：
     - 轨道顶部标尺每个分镜区块下追加基于 `estimateCommandSeconds` 计算的估算时长（如 `约 4.2s`），拖拽缩放浮标同步显示「覆盖 N 列 · 约 X.Xs」。
     - 轨道网格区重构为「顶部标尺吸顶 + 左侧轨道头吸左 + 主区双向独立滚动」，并增加工具栏筛选「仅显示本幕有内容的轨道」与图例弹窗（直观解释跨幕继承斜纹、更新点标记、固化点）。
  4. **阻挡文案人话化与 BGM 截断合并**：
     - 重写 `editor_timeline.dart` 中 `blockedReasonFor` 的全部提示，用创作者语言指出具体阻挡物与解除办法（例如「右侧遇到『停止音乐』指令，可删除该退场指令或点击『移除截断并延长』」）。
     - 当右缘拖拽遇到单轨退场指令或同轨同素材的下一段时，在右键/松手快捷提示中提供「移除中间退场并合并区间」一键操作。
- **涉及文件**：`lib/story_editor/timeline/editor_timeline.dart`、`lib/story_editor/timeline/editor_timeline_view.dart`、`lib/story_editor/timeline/editor_timeline_panel.dart`、`lib/story_editor/timeline/editor_timeline_materials.dart`。
- **迁移与风险**：改为按落点插入会改变既有 `story_editor_timeline_view_test.dart` 中断言 `insertAfter(playhead)` 的测试，需同步更新测试与 [剧情编辑器](story-editor.md) 说明。

### L-06 视频导出实时构图预览、前置预检与多预设复用管线（P0-8, P1-14）
- **对应断点**：选 9:16 竖屏或 3:4 卡片完全看不到成片构图（不知是上下模糊边而非裁切）；`[Video]` 跳过、缺失素材、30 分钟上限截断全在渲染完才暴露；发 B 站 + 小红书必须重渲两遍；长导出弹窗模态锁死且失败需重选路径。
- **架构与交互设计**：
  1. **配置页实时构图预览**：
     - 在预设卡片区域右侧（宽屏）或下方（窄屏）嵌入实时构图预览框，直接复用 `StageFramePainter` 离屏渲染当前作品 1–2 个代表帧（例如首个含对白和立绘的帧、分支选项帧），按所选预设的 `VideoCanvasLayout`（16:9 / 9:16 / 3:4）与「二创角标」开关即时合成缩略图。
     - 选竖屏/卡片预设时明确标注「采用 16:9 完整舞台居中 + 上下氛围延伸，不裁切立绘与台词」。
  2. **前置预检（Preflight Simulation）**：
     - 点「开始导出」后、弹系统保存路径前，先跑一次纯逻辑预演（不渲染像素、不解码音频，耗时通常在 1 秒内），展示「导出预检确认面板」：
       - 预计成片总时长、总帧数、粗略预估体积与参考耗时；
       - 风险与跳过清单：列出全部将被跳过的 `[Video]` 指令位置、未缓存或拉取失败的音频/图片清单、是否触发 30 分钟（1800s）截断上限；
       - 当前已选分支路线摘要。
     - 用户确认无误后再选保存路径进入渲染；存在缺失资源时提供「去定位修复」或「忽略并继续导出」。
  3. **多预设批量导出与渲染帧复用**：
     - 预设卡支持多选（例如同时勾选「B 站 1080p」与「小红书 9:16」），导出目标改为选定输出目录自动命名多个文件。
     - 后端管道按同一画布比例分组复用离屏渲染帧与已混音 PCM；即使比例不同（16:9 与 9:16），也完整复用步骤 1 的素材加载、步骤 2 的逻辑预演与步骤 3 的音频混音结果，避免重复 I/O 与混音。
  4. **导出后台化与失败原地重试**：
     - 导出进行中允许点击「最小化到后台」，将弹窗收起为编辑器底部悬浮进度条（保留百分比、预计剩余时间与取消按钮），完成后弹系统通知/应用内横幅点击召回完成态。
     - 导出失败后保留上次配置与已选输出路径，直接提供「原地重试」按钮而不再重复弹出系统文件选择器。
- **涉及文件**：`lib/story_editor/export_video/video_export_dialog.dart`、`lib/story_editor/export_video/video_export_config.dart`、`lib/story_editor/export_video/video_export_backend_io.dart`、`lib/story_editor/export_video/video_export_args.dart`、`lib/story_editor/workspaces/story_editor_project_flows.dart`。
- **风险控制**要求编码器只写本次任务的临时目录。取消或失败时终止活跃编码进程，只清理本次临时输出，保留旧文件和已经完成的预设。批量导出在成片就绪后排他创建目标文件，同名时依次追加 ` (1)`、` (2)`，完成列表返回实际路径。Android 端仍保持前台导出约束，通知栏进度见第六节。

### L-07 窄屏与移动端工作流补齐（P1-15）
- **对应断点**：结构树在窗口 `<1100px` 直接消失且不可折叠；移动端砍掉剧本台与工具栏搜索，导致跨分镜批量改说话人不可达，且长按手势同时绑定拖拽和菜单易误触。
- **架构与交互设计**：
  1. **响应式结构树与抽屉**：
     - 桌面结构树支持拖拽调宽（180–340px）与一键折叠，将常驻断点从 `1100px` 放宽至 `960px`；`<960px` 时在顶栏提供显式「结构树」按钮呼出侧边滑出抽屉（完整保留幕/镜层级、标记色、备注与警告筛选），取代仅能看当前幕的孤立下拉框。
  2. **移动端补齐检索与跨分镜批量改说话人**：
     - 移动端窄屏顶栏恢复高频「搜索」图标（不再藏进二级作品操作菜单）。
     - 在作品操作菜单开放独立的「跨分镜批量替换说话人」弹窗（复用现有 `_batchReplaceScriptSpeaker` 逻辑，支持选择原说话人并一键替换全作品/指定幕），无需依赖桌面端宽屏表格。
     - 移动端指令行手势职责分离：行尾手柄专属负责拖拽重排，行体长按专属负责进入多选模式并弹出底部 `AkBatchActionBar`，消除长按拖拽与呼出菜单的手势冲突。
- **涉及文件**：`lib/story_editor/story_editor_page.dart`、`lib/story_editor/panels/editor_structure.dart`、`lib/story_editor/workspaces/story_editor_page_widgets.dart`、`lib/story_editor/workspaces/editor_board.dart`。
- **验收标准**：`test/story_editor/story_editor_mobile_test.dart`、`test/story_editor/story_editor_navigation_test.dart` 覆盖 960px 断点结构抽屉、移动端批量替换说话人及手势不冲突。

---

## 五、分阶段实施路径与依赖关系

```mermaid
flowchart LR
    B1["Batch 1: 全部 S 级小改动 (S-01 ~ S-14)\n止血丢数据 + 高频快捷操作"]
    L1["L-01: 派生按段拆镜与异步队列"]
    L2["L-02: 可信预览舞台架构"]
    L3["L-03: 音频语义与素材管理升级"]
    L4["L-04: 剧本台写作重构"]
    L5["L-05: 轨道拖拽与固化重构"]
    L6["L-06: 视频预览/预检/多预设"]
    L7["L-07: 窄屏与移动端补齐"]

    B1 --> L1
    B1 --> L2
    B1 --> L3
    B1 --> L4
    B1 --> L5
    L2 --> L6
    L3 --> L1
    L4 --> L7
    L5 --> L7
```

### 推荐执行节奏

1. **Batch 1（先全部收口 S-01 ~ S-14）**：
   - 聚焦消灭两处静默丢数据（S-01、S-02）、打通试播定位闭环（S-03）、补齐高频创作者操作（S-04、S-05、S-06）与导出/离线低成本快修（S-07 ~ S-14）。
   - 该批次不改动核心数据契约，风险最低，但能让原创与派生两大场景的体感摩擦显著下降。
2. **Batch 2（并行推进 L-01 ~ L-05）**：
   - `L-03`（音频语义与资产管理）与 `L-01`（派生按段拆镜）天然协同：补齐场景与音频语义后，派生分幕副标题与找素材体验同步提升。
   - `L-02`（可信舞台）、`L-04`（剧本台）与 `L-05`（编排台轨道）文件边界清晰，可独立立项逐个验收。
3. **Batch 3（收尾 L-06 与 L-07）**：
   - `L-06` 依赖 `L-02` 稳定后的离屏帧与分支路线契约，完成后打通二创视频主从创作到多平台发布的全闭环。
   - `L-07` 在桌面三工作区交互稳定后统一对齐平板与移动端体验。

### 统一回归验收命令

每次完成单项或单批次改造后，在项目根目录执行：

```sh
flutter analyze --fatal-infos
flutter test test/story_editor/
```

涉及 `tool/editor_materials/` 数据构建（如 `L-03`）时，额外执行：

```sh
dart run tool/editor_materials/build.dart --offline
flutter test test/tool/
```

## 六、实施后复核与待办

2026 年 12 月 20 日对照本方案复核 `e6d3ae8..917bce0`。本节按实际影响重新分级，P1 编号沿用审查报告，S / L 编号指向原方案。两项 P0（导出误删旧文件、多选输入丢失）的回归要求已并入 L-06 和 S-01。以下 13 项 P1 和 8 项 P2 仍待处理。

### 6.1 P1 核心功能修复

“实测”来自 Windows 上的 Flutter 控件、回调或模型测试。“代码核查”表示沿调用路径发现的风险，需补运行验证。修复时先保留能重现问题的用例，再按最后一列验收。

| 编号与方案 | 入口与复核结果 | 修复与验收要求 |
| --- | --- | --- |
| 03 · L-04 | **剧本台查找替换，实测**。82 行跨两幕，界面仅显示当前幕，整部作品搜索跳到第 2 处时可直接替换隐藏行。 | 显示搜索范围，跨幕时切到目标幕或解除冲突筛选。远处行尚未构建时先滚动并定位，高亮可见后才允许「替换当前」。验证上一处、下一处和撤销。 |
| 04 · L-05 | **编排台右侧立绘，回调实测**。旧版双人 `Character` 的右轨替换写到左侧 `name`。 | 复用片段来源地址和字段。替换右侧只改 `name2`，左侧、继承来源和其他分镜按所选操作保持正确，撤销后恢复双人原图。 |
| 05 · L-03 | **批量替换素材，模型实测**。背景与 CG 共用同一图片键时，只换背景也改了 CG。 | 向导按 `FieldType` 和资源键匹配，预览数量与实际改动一致。另测素材管理的「替换文件」仍可迁移该文件的全部引用。 |
| 06 · S-07 | **最近删除，实测**。恢复写盘失败后列表仍显示成功，重启后作品仍有删除标记，可能被到期清理。 | 删除与恢复均应等待存储结果。失败保留原分组、提示原因并允许重试。模拟写失败、重启、重试成功和到期清理，核对列表与磁盘。 |
| 07 · L-02 | **舞台分支，实测**。同一镜内选乙线，静态预览为乙，播放却走甲。 | 定位与播放共用决策索引和路线。覆盖同镜两条条件对白、多个决策点及跳转后续播，实际对白与路线选择一致。 |
| 08 · L-02 | **有声舞台，代码核查**。暂停设置音频暂停标记，继续播放时复用输出却没有恢复标记。 | 恢复画面时同步恢复音频。验证暂停期间静音、继续后原 BGM 和新音效可听，跳转后循环音轨正确且不重复起播。 |
| 09 · S-03 | **全屏试播，实测**。正常退出误报失败，警告中的「前往」只关闭弹窗。 | 仅真实异常显示失败。消费警告返回的位置，退出试播并选中对应幕、镜、指令。分别验证普通退出、退出定位、警告跳转和异常。 |
| 10 · L-06 | **视频构图预览，代码核查**。代表帧使用空素材目录与纹理，未传分支选择，竖屏延伸与成片不一致。 | 复用成片的资源、路线与构图逻辑。对照同一帧的背景、立绘、字幕、角标和竖屏延伸。未加载成功时明确标为示意图。 |
| 11 · L-06 | **当前镜视频预检，实测**。前镜继承背景和本镜左右立绘都缺失，预检只报左侧。 | 合并进入选区时的有效状态和选定路线实际执行的指令依赖。三项缺失均应列出并能跳转，未选路线不误报。 |
| 12 · L-06 | **后台失败重试，代码核查**。作品 A 导出最小化后切到 B，召回可能用 A 的路径导出 B 或另一镜。 | 将任务绑定到作品快照、范围、幕镜坐标与配置。若改用当前内容，先明确提醒并重新预检、确认路径。验证同作品切镜及跨作品召回。 |
| 13 · L-07 | **窄屏指令列表，实测**。390×844 下轻点一行就出现批量条，取消后仍显示。 | 区分当前指令与多选模式。轻点只选中，长按进入多选，取消退出多选且保留当前指令，行尾手柄仍能排序。 |
| 14 · S-03、L-07 | **窄屏试播，实测**。320×780、有警告时切换倍速，控制栏向右溢出 30 像素，退出按钮中心无法点中。 | 始终保留退出和播放控件，次要信息换行或收起。在有无警告、不同倍速下检查布局并实际点击退出。 |
| 15 · L-03、L-05 | **素材箱，回调实测与代码核查**。编排台音效、特效菜单执行后指令数不变，演出台未挂载方案中的素材条。 | 补齐音效通道和特效图层选择，在目标轨插入对应指令并可撤销。两台共享作品常用素材，重新打开作品后仍可用。 |

### 6.2 P2 交互与方案取舍

以下为实现与原方案的差距及建议。涉及产品取舍的项目先明确期望行为，再同步界面、维护文档和测试。

| 方案 | 当前问题 | 建议与验收依据 |
| --- | --- | --- |
| S-08 | 阅读台本 TXT 仍与纯脚本并列在「数据与高级格式」。 | 将阅读台本移至「发布与分享」，将纯脚本标为「指令源码」。检查两个 TXT 入口的用途说明和实际内容。 |
| S-14 | 「仅显示已缓存」只排除了已知加载失败项，未请求过的素材也能通过。 | 按资源 URI 与作品作用域查询缓存，计入本地和内嵌资源。断网冷启动时验证未请求、已缓存、已失效三类资源。 |
| S-06 | 「连续选择」多次选取只返回最后一项。 | 若用于比较候选，改为「选好后确认」。若用于连续配置，提供逐项应用或多项返回，并规定完成和取消的行为。 |
| L-01 | 官方派生固定按段、无拆镜预览，冷启动时素材索引可能尚未就绪，幕名先写成英文键。 | 优先复用手动导入的策略选择与预览。若保留快速派生，明确默认策略和预览入口。用已缓存剧情冷启动，确认中文幕名不受索引加载顺序影响。 |
| L-04 | 「仅看本次导入」按整镜筛选，追加到当前镜时包含旧对白。 | 按新增行身份或范围筛选。对包含旧台词的分镜执行追加、筛选、全选和批改，旧台词应保持原样。 |
| L-05 | 标尺按指令组合猜测是否固化，部分勾选会漏标，手写同组合会误标。 | 要精确标识时记录实际固化操作并兼容旧草稿。若沿用推断，提示「可能的状态重设点」。验证部分勾选、手写组合、撤销和重开。 |
| S-13、L-06 | 点击预设卡预览会改变批量勾选，切换封装后扩展名仍取预设默认值。 | 卡片切换预览，复选框决定导出集合。按最终配置生成扩展名，核对 MP4 与 WebM 的文件名、实际封装及结果列表。 |
| L-06 | 帧复用要求画幅、宽、高、帧率均相同，同为 16:9 的 1080p 和 2K 仍分别渲染。Android 已有前台提醒，分支未补原生通知栏进度。 | 明确共享素材、预演、混音和共享像素帧的不同条件，再决定是否增加缩放复用。Android 单独确认通知栏进度需求，若保留则真机验证进度、取消和结束清理。 |

# 素材语义索引

本文件说明 `tool/data/` 下素材语义表的维护口径与离线构建流程，供素材选择器中文检索、分类浏览、检查器语义回显以及剧情助手工具调用使用。所有语义表最终由 `tool/editor_materials/build.dart` 编译写入 `assets/editor/material_index.json`（保持 `schema: 1` 向后兼容）。

## 一、音频语义表（`tool/data/editor_audio.json`）

### 数据来源与规模

- 键来自 `tool/editor_materials/script_scanner.dart` 扫描官方剧情脚本得到的音频键集合，形式保留脚本原样，例如 `$m_bat_game02_loop`、`$d_gen_dooropen` 的 `$` 前缀是脚本变量语法的一部分，不能剥离。
- 当前覆盖 619 条：高频 BGM 前 300 条，加上按键名可客观判别含义的通用音效 319 条（`d_*`、`p_*`、`b_*`、`e_*`、`sound_beta_*` 等）。
- 构建时 `parseCuratedAudio` 会校验每条键都存在于已知音频集合中，并拒绝空键、大小写重复键、非法字段和非空约束以下的对象。

### 命名原则

音频语义表的目标是让检索与分类可用，不是给曲目起名。

- `label` 只描述键名已表达的含义。音效使用标准中文动作或状态词，例如 `$d_gen_dooropen` 写作「开门」、`$d_gen_walk_n` 写作「脚步」、`$d_gen_heartbeat` 写作「心跳」。
- BGM 按键名 token 逐段翻译后拼接，例如 `$m_bat_game02_loop` 写作「战斗 活动玩法 循环」。未核实官方曲名的条目只保留键名 token 与「前奏」「循环」「变奏」等客观词，禁止臆测曲名。
- `category` 取固定词表中的客观类型，当前使用的分类为「战斗·紧张」「战斗·首领」「剧情·氛围」「日常·舒缓」「环境·自然」「环境·机械」「动作·打击」「动作·细节」「动作·门窗」「动作·脚步」「源石技艺·法术」「界面·提示」「情绪·人声」「情绪·悲伤」「人群·氛围」「轻松·诙谐」。新增分类要同时能覆盖一批键，不能为单条键造词。
- `aliases` 收录可搜的中文同义词与官方出处篇章名。出处直接取自 `material_index.json` 中该键的 `stories` 前若干项，属于已存在的事实数据，不作为曲名使用。
- 键名语义不足以判断时，宁可只给分类与出处，也不编造中文别名。
- **音乐展示与分类边界**：编辑器中的音乐（`FieldType.music`）不再展示 `editor_audio.json` 里的机械翻译标题与旧情绪分类，改为在运行时按官方音频路径/键名前缀归为「剧情」「关卡」「系统·活动」（其余占位项归「其他」），卡片与检查器仅展示原始键名与剧情出处；`material_index.json` 中的 `stories` / `scriptCount` 及既有 `aliases` 仍保留用于排序和搜索。音效（`FieldType.sound`）维持既有语义标签与分类不变。

## 二、背景、CG 与高频立绘表情语义表

### 数据文件与字段契约

1. **`tool/data/editor_scenes.json`**（写入 `material_index.json` 的 `backgrounds` 与 `cgs` 节点）：
   - `label`：4–12 字中文场景/画面名（人工已审定的名称如 `bg_corridor`「罗德岛走廊」、`bg_lungmen_n`「龙门夜景街角」默认保留不被自动覆盖）。
   - `category`：固定受控分类。背景取「室内·建筑」「城邦·街景」「自然·野外」「废墟·战场」「纯色·光效」「其他」；CG 取「人物特写」「群像互动」「战斗动作」「场景风光」「物件意象」「纯色·光效」「其他」。
   - `aliases`：检索同义词或短语数组。
   - `summary`：一句话客观画面描述，交代主体、构图、光线色调与氛围，不编造画面外剧情设定。
   - `tags`：结构化短标签数组（涵盖时段、天气光效、空间地点、色调氛围及 CG 主体构图）。
   - **展示边界**：人工素材选择器中，背景与立绘展示上述中文语义名与分类；CG 保留顶部受控分类筛选栏，但每张 CG 卡片标题保持原键可读名、不展示 AI 泛化标题，完整元数据仍保留在 `material_index.json` 与后台检索词中，供剧情助手（Agent）查询与关键词搜索使用。
2. **`tool/data/editor_expressions.json`**（写入 `material_index.json` 的 `characterArt[baseKey].expressions`）：
   - 结构为 `baseKey（小写） -> 规范差分后缀（#N 或 #N$B） -> 2–6 字中文表情/神态标签`。
   - 覆盖高频多差分立绘（出场数达到阈值或排名前列的人物形象）；构建时由 `parseCuratedExpressions` 校验键合法性与基础键存在性。
3. **多角色共用立绘检索（`sharedPersonIds` 与 `tool/data/editor_art_shared.json`）**：
   - `characterArt[baseKey].sharedPersonIds`（可选数组，保持 `schema: 1` 向后兼容）仅补充检索关联人物 ID，不改变 `personId` 主归属与卡片标题。
   - 构建器自动汇总两类共用关系：`artCandidates` 冲突键（`ambiguousArtKeys`）和显式 `null` 忽略键下仍出现的 `artCandidates`（如通用干员剪影 `char_013_riop`、`char_016_medic`），再合并可选人工表 `tool/data/editor_art_shared.json` 中的补充关联（自动剔除与 `personId` 重复的 ID）。
   - 构建报告 `build/assets/reports/editor/report.json` 同时输出 `unboundOperatorAvgCandidates`，提示尚未绑定到干员、但在单人站台时说话人高比例命中干员的 `avg_npc_*` / `avgnew_npc_*` 键，供人工复核录入 `tool/data/editor_art_overrides.json`。

### 离线视觉打标与增量补标流程

当游戏版本更新新增背景、CG 或高频角色立绘时，可用纯 Dart 离线打标工具 `tool/editor_materials/tagger.dart` 增量补标（仅此工具调用外部视觉模型，API 配置保存在不入库的 `.temp/material_tagger.json`）：

1. 小样试跑与人工抽图复核（输出到 `.temp/material_tagger_pilot/`，不改 `tool/data/`）：

   ```bash
   dart run tool/editor_materials/tagger.dart --pilot --grid-size 9
   ```

2. 增量写入 `tool/data/`（自带 JSONL 断点续跑，默认跳过已有 `summary` + `tags` 或已有表情映射的条目，并保留已有手工 `label`）：

   ```bash
   dart run tool/editor_materials/tagger.dart --apply --grid-size 9
   ```

## 三、重建索引与校验

1. 离线重建索引：

   ```bash
   dart tool/build_assets.dart --offline
   ```

   [统一入口](character-archive.md#构建验收与打包)从缓存和最新人工表重建四组产物，不会访问网络或调用大模型。只预览差异可加 `--dry-run`。上游变量表缺少的历史键 `$p_atk_smg_n`、`$sys_friend_intro` 和 `$sys_friend_loop` 保留告警，新增缺口会阻止发布。

2. 运行测试校验：

   ```bash
   flutter test --no-pub \
     test/tool/editor_materials_tool_test.dart \
     test/tool/editor_materials_tagger_test.dart \
     test/story_editor/story_editor_material_index_test.dart \
     test/story_editor/story_editor_inspector_test.dart \
     test/story_editor/story_editor_timeline_view_test.dart
   ```


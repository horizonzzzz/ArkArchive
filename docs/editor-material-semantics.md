# 素材语义索引

本文件说明 `tool/data/editor_audio.json` 的维护口径。该表由离线构建脚本写入 `assets/editor/material_index.json` 的 `audio` 节点，供素材选择器的中文标签、分类、别名搜索与检查器语义回显使用。

## 数据来源与规模

- 键来自 `tool/editor_materials/script_scanner.dart` 扫描官方剧情脚本得到的音频键集合，形式保留脚本原样，例如 `$m_bat_game02_loop`、`$d_gen_dooropen` 的 `$` 前缀是脚本变量语法的一部分，不能剥离。
- 当前覆盖 619 条：高频 BGM 前 300 条，加上按键名可客观判别含义的通用音效 319 条（`d_*`、`p_*`、`b_*`、`e_*`、`sound_beta_*` 等）。
- 构建时 `parseCuratedAudio` 会校验每条键都存在于已知音频集合中，并拒绝空键、大小写重复键、非法字段和非空约束以下的对象。

## 命名原则

音频语义表的目标是让检索与分类可用，不是给曲目起名。

- `label` 只描述键名已表达的含义。音效使用标准中文动作或状态词，例如 `$d_gen_dooropen` 写作「开门」、`$d_gen_walk_n` 写作「脚步」、`$d_gen_heartbeat` 写作「心跳」。
- BGM 按键名 token 逐段翻译后拼接，例如 `$m_bat_game02_loop` 写作「战斗 活动玩法 循环」。未核实官方曲名的条目只保留键名 token 与「前奏」「循环」「变奏」等客观词，禁止臆测曲名。
- `category` 取固定词表中的客观类型，当前使用的分类为「战斗·紧张」「战斗·首领」「剧情·氛围」「日常·舒缓」「环境·自然」「环境·机械」「动作·打击」「动作·细节」「动作·门窗」「动作·脚步」「源石技艺·法术」「界面·提示」「情绪·人声」「情绪·悲伤」「人群·氛围」「轻松·诙谐」。新增分类要同时能覆盖一批键，不能为单条键造词。
- `aliases` 收录可搜的中文同义词与官方出处篇章名。出处直接取自 `material_index.json` 中该键的 `stories` 前若干项，属于已存在的事实数据，不作为曲名使用。
- 键名语义不足以判断时，宁可只给分类与出处，也不编造中文别名。

## 维护流程

1. 在 `tool/data/editor_audio.json` 增删条目，键必须是索引中真实存在的音频键。
2. 重新构建索引：

   ```bash
   dart run tool/editor_materials/build.dart --offline \
     --cache .cache/editor-materials \
     --stories-cache .cache/character-archive/stories
   ```

   `--cache` 与 `--stories-cache` 指向本地已有缓存，离线模式不会访问网络。

3. 校验：`flutter test --no-pub test/tool/editor_materials_tool_test.dart` 会核对仓内语义表与重建后的索引逐条一致，并要求 BGM 覆盖不少于 300 条。

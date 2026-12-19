# 剧情编辑器资源选择语义化设计方案

> 本文是剧情编辑器素材语义索引与选择器重构的详细设计文档，与 [`story-editor.md`](story-editor.md) 和 [`character-archive.md`](character-archive.md) 配套。第 2 节保留改造前的基线。当前实现、复核范围和验收方式以本节及第 8 节为准。

---

## 当前实现与数据范围

2026 年 12 月 18 日使用本地缓存的 2,084 篇官方剧情、人物档案 `61810f2b61809cc1` 和 PRTS 目录构建快照 `2aed5542b82d8d5a`。统计以 `build/editor_materials/report.json` 为准。

- 1,898 个立绘基础键中，1,112 个能关联到人物档案。`avg_` 开头且不含 `avg_npc_` 的键命中 354/355，`avg_npc_` 命中 534/1,313。未确定归属的基础键仍可单独检索。一级列表排除 `char_empty` 和 6 个没有有效差分的占位键，未上传本地图片时共有 1,658 张卡片，每页 24 张，共 70 页。
- 一级只检索人物及形象信息，包括别名、阵营、形态名、代表篇章和基础键。13,713 条差分中只有 431 条提供别名。二级按形象列出真实缩略图、编号和上游别名，不索引表情编号、别名或情绪词。
- 同一人物可有不同立绘。`avg_003_kalts_1` 的 15 个差分使用表情叠加，`char_003_kalts_1` 的 5 个差分使用独立图片，两套均保留。只折叠同一人物下完整图片签名集合一致的形象。打开或退出选择器不修改现有键。
- 索引收录 1,108 个背景键、1,939 个 CG 键和 2,179 个剧情音频引用键。`stories` 最多保留三个代表篇章，搜索覆盖这些篇章。精确场景名沿用已复核的两条记录。私人差分备注和批量人工命名留待后续。
- 随包 `media_catalog.json` 保存 `characters`、`variables`、`backgroundPpu` 三张精简目录表，支持首次离线选择。静态 CG 清单取自 `material_index.json`。联网时后台合并 PRTS 新键。安装包不包含这些素材的图片和音频文件。

## 1. 目标、范围与设计约束

### 1.1 目标
解决剧情编辑器在立绘、背景、CG、BGM/音效四类素材选择中的四个核心问题：
1. **语义缺失**：最高频的 `avg_*` / `avg_npc_*` 立绘与绝大多数背景、CG、BGM 仅显示原始资源键，无法按中文人名、别名、阵营或活动篇章搜索。
2. **结构不可用**：立绘选择器将基础键与全部差分平铺成约 15,600 条（650 页），且 `face_overlay` 类差分缩略图只渲染 `body`，同一角色的十余个表情视觉完全一致。
3. **排序与分类失真**：立绘的「罗德岛」分类覆盖过窄且对 `avg_*` 失效，「常用」依赖硬编码列表；背景与 CG 缺乏按真实使用频次的排序。
4. **性能与离线短板**：选择器在每次 `build()` 中对 15,600 条记录做全量线性匹配，缩略图直接解码原图；CG 列表强依赖在线分页请求 `explore` API，离线时不可用。

### 1.2 硬性约束
- **规范键不可变**：语义标签、分类、出场篇章和去重视图仅用于编辑器展示与检索，写入剧本命令的规范资源键（如 `avg_003_kalts_1#2`、`bg_corridor`）保持原样，不参与 PRTS 资源地址解析。
- **禁止按资源键猜场景名**：背景、CG、BGM 不根据英文键名自动翻译或猜测中文场景名；客观语义仅来自全量官方剧情的真实出场统计，精确中文场景名仅来自人工复核表。
- **品牌组件规范**：选择器与回显界面统一使用 `lib/app/theme/components/` 下的 `Ak*` 组件与 `lib/app/theme/tokens/` 设计 Token，不引入被禁用的 Material 交互控件。
- **兼容已有剧本**：现有作品或派生剧情中已引用的旧键（例如被去重折叠的 `char_*` 同图键）在打开选择器时必须能正确回显、定位并高亮。

---

## 2. 改造前的诊断与实测数据

### 2.1 数据链路与缺陷定位

| 素材类型 | 当前数据源 | 当前语义名来源 | 现状与主要缺陷 |
| --- | --- | --- | --- |
| 立绘 | `avg/character.json`（1,898 基础键 / 13,713 差分） | 人物档案反查 | `editor_material_index.dart:53-56` 仅匹配 `op:char_*` 形态，约 11%（204 键）命中；高频 `avg_*` 全部落入「其他」 |
| 背景 | `avg/background.json`（1,091 键） | 人工映射 `_scenes` | 仅 2 条映射，其余按字典序平铺原始键 |
| CG | `explore` API `type=image`（1,926 键） | 无 | 全部原始键；每次新会话串行分页拉取，且丢弃服务端 `scriptCount`；离线报错 |
| BGM / 音效 | `story_variables.json` | 无 | 变量名 + 路径，无频次与出处信息 |

### 2.2 关键代码问题
1. **前缀与形态匹配缺口**（`lib/story_editor/project/editor_material_index.dart:52-70`）：仅比对 `person.id.replaceFirst('op:', '')`，既不处理 `avg_*`，也不检查 `person.forms` 中的异格形态 ID，也不覆盖 `avg_npc_*`。
2. **硬编码常用项失效**（`editor_material_index.dart:31-33, 92-100`）：`_commonCharacters` 硬编码 `char_003_kalts`，无法匹配官方剧本主流的 `avg_003_kalts_1`；`_commonScenes` 仅含 2 个键。
3. **扁平展开与重复计算**（`lib/story_editor/panels/editor_materials.dart:205-273`）：`matches` 是无缓存 getter，每次输入字符、切换分类或翻页都会把 1,898 个基础键与 13,713 个差分重新平铺，并对每条执行 O(1,092) 人物档案扫描。
4. **原图直出与表情同图**（`editor_materials.dart:440-459`）：立绘缩略图仅取 `catalog.character(key)?.body` 且直接 `Image.memory` 解码原图，未合成 `face_overlay`，也未复用 `EditorPreviewResources.loadThumbnail` 的降采样与 LRU 缓存。
5. **同人多套立绘混排**：旧列表按键平铺，无法区分同一人物的不同形象与同图别名。
6. **语义名作用域过窄**：`EditorMaterialIndex` 目前仅在 `editor_materials.dart` 调用，检查器（`editor_inspector.dart`）与时间轴素材箱（`editor_timeline_materials.dart`）仍直接展示原始键。

### 2.3 可命名性实测基线
基于随包人物档案（1,092 人，403 位干员 / 689 位 NPC，扫描 2,084 篇官方剧情）对 `avg/character.json` 全部 1,898 个基础键做「`avg_ → char_` 形态变换 + `details/*.json` 中 `artCandidates` 反查」联合解析：

| 键类别 | 可命名 / 总数 | 覆盖率 | 说明 |
| --- | --- | --- | --- |
| `avg_*`（干员剧情立绘） | 331 / 354 | 94% | 使用频次最高的一类，剩余多为少量命名例外（如 `avg_6d5_1`、`avg_doc_1`） |
| `avg_npc_*` | 546 / 1,313 | 42% | 未命中部分主要为未建卡路人、敌人、道具化立绘 |
| `char_*`（含皮肤变体） | 125 / 204 | 61% | 未命中部分主要为皮肤/特殊后缀变体（如 `char_002_amiya_summer_2`） |
| **合计** | **1,022 / 1,898** | **54%** | 覆盖绝大部分高频剧情出场立绘 |

---

## 3. 核心架构决策汇总

本方案已确认的关键决策如下：

| 维度 | 最终决策 | 核心理由 |
| --- | --- | --- |
| 频次与分类主来源 | **构建期全量官方脚本静态快照**，运行时仅用 `MediaCatalog` 增量补齐新资源 | 离线可用、打开即排好序、避免 `explore` API 多次分页请求，且同步覆盖 BGM |
| 构建产物与模块边界 | 新建独立构建器 `tool/editor_materials/`，产出 `assets/editor/material_index.json` | 不耦合 `tool/character_index/bundle.dart` 的人物档案验收门禁；仅存 `personId` 引用，不冗余拷贝人物资料 |
| 背景/CG/BGM 客观语义 | 将构建期扫出的**高频出场活动/篇章名**写入搜索别名与卡片副标题，叠加人工 `editor_scenes.json` 精确命名 | 100% 基于客观事实，不猜场景名，立刻赋予 1,091 张背景、1,926 张 CG 和 BGM 实用检索能力 |
| 编辑器生效范围 | 抽象为共享语义服务，优先重构选择器，并**顺手给检查器与时间轴素材箱加上语义名回显** | 避免选择器里看到中文名、选中后检查器和素材箱又变回原始键的割裂体验 |
| 立绘二级页组织 | 顶部按基础键提供**「形象/服装」切换胶囊**（附差分数量），下方仅展示当前形象的差分网格 | 避免多换装角色（40–80 个差分）在单页过度冗长 |
| 同图双键去重 | 按解析后图片 URI 去重，**优先保留剧情引用频次更高的键（同频次优先 `avg_*`）**；旧键打开时仍正常定位高亮 | 兼顾官方剧本主流习惯、去重简洁度与历史剧本兼容性 |
| 未归属立绘基础键 | 按基础键收拢为独立卡片（不平铺差分），在「全部」中按出场频次统一排序，支持按原键与出场篇章搜索 | 消除 650 页膨胀，同时高频未建卡 NPC 仍易找到 |
| 立绘分类与「常用」 | `全部 / 常用 / 干员 / NPC·敌人 / 本地上传 / 其他`，阵营改为支持搜索框直搜；「常用」按频次动态判定 | 修正非罗德岛干员全部掉入「其他」的问题，移除硬编码常用表 |
| `face_overlay` 缩略图 | 懒加载 + 同基础键复用已解码 `body`，仅拉取轻量 `face` 在离屏 `Canvas` 合成降采样缩略图并进 LRU 缓存 | 解决同角色表情缩略图雷同问题，同时控制网络流量与解码内存 |
| 背景/CG 分类与离线兜底 | 细分场景分类仅在有匹配条目时显示（避免空分类）；CG 在无网/`explore` 失败时自动回退构建期静态 CG 列表 | 消除初期空标签干扰，保证离线编辑体验完整 |
| 交付节奏 | 合并为**两阶段**：阶段一一次性落地四类素材核心体验；阶段二落地人工场景 CSV 复核与可选草稿备注 | 统一构建器顺手产出四类频次与篇章，阶段一收益最大化 |

---

## 4. 构建期数据流水线（`tool/editor_materials/`）

### 4.1 目录结构与职责

```text
tool/
  editor_materials/
    build.dart           # CLI 入口、参数解析、增量缓存与原子落盘
    character_mapper.dart# 立绘基础键 → personId 归属与例外校验
    script_scanner.dart  # 全量官方脚本扫描，统计四类素材 scriptCount 与 stories
    exporter.dart        # 阶段二：导出 scene_candidates.csv / bgm_stories.csv
  data/
    editor_scenes.json       # 人工复核的背景/CG 中文场景名、分类与别名
    editor_art_overrides.json# 人工复核的立绘基础键例外归属表（如 avg_6d5_1）
assets/
  editor/
    material_index.json  # 随包发布的统一语义索引资产
    media_catalog.json   # 立绘差分、背景和变量目录
```

同时在 `pubspec.yaml` 的 `flutter.assets` 下注册两份 JSON。

### 4.2 输入源与缓存复用
- **人物档案**：直接读取已验收打包的 `assets/characters/index.json` 与 `assets/characters/details/*.json`（不重复拉取 PRTS Wiki 人物页）。
- **官方资源表**：读取 `story_variables.json`、`avg/character.json`、`avg/background.json`，优先复用本地缓存目录（默认 `.cache/editor-materials/`），支持 `--offline` 离线复现与 `--refresh` 强制刷新。
- **官方剧情脚本**：复用 `tool/character_index` 已下载的脚本缓存目录（默认 `.cache/character-archive/stories`，可通过 `--stories-cache` 指定）及 `story_review_table` 篇章标题映射。
- **CG 静态清单**：构建期从官方脚本扫描收集全部 `[Image]` / `[LargeImg]` 引用的 CG 键，并合并 `explore` API `type=image` 全量列表，确保未在主线/常规脚本中出现但存在于图库的 CG 也纳入静态兜底集合。

### 4.3 CLI 设计

```sh
# 标准构建（使用本地缓存，缺失项联网补充）
dart run tool/editor_materials/build.dart

# 完全离线复现（依赖已有缓存）
dart run tool/editor_materials/build.dart --offline

# 强制刷新上游资源表并重新构建
dart run tool/editor_materials/build.dart --refresh

# 阶段二：同时导出背景/CG/BGM 人工复核草稿 CSV
dart run tool/editor_materials/build.dart --export-candidates
```

输出采用临时目录写入 + 原子替换策略（与 `tool/character_index/build.dart` 一致），构建失败时保留原有 `assets/editor/material_index.json`。

### 4.4 立绘基础键归属算法（`character_mapper.dart`）
对 `avg/character.json` 的每个基础键 `rawKey`（统一按小写规范化 `baseKey` 索引，保留原始大小写供必要时参考），按严格优先级归属：

1. **手工覆盖表（`tool/data/editor_art_overrides.json`）**：
   - 格式：`{ "avg_6d5_1": "op:char_...", "avg_doc_1": "npc:..." }`（或 `null` 显式标记不归属）。
   - 校验：所有非空目标 `personId` 必须在 `assets/characters/index.json` 中存在，否则构建直接失败（防止悬空引用）。
2. **`details/*.json` 的 `artCandidates` 反查**：
   - 解析每位人物详情页 `artCandidates` 中的文件名（如 `Avg_avg_npc_177_1.png` 归一化提取 `avg_npc_177_1`），建立 `artBaseKey -> Set<personId>` 反查表。
   - 若某键唯一归属一位人物，则直接绑定；若多个人物共享同一通用立绘模型（冲突），记录到 `report.json` 的 `ambiguousArtKeys` 并不自动绑定（除非手工覆盖表指定）。
3. **干员 ID 与 `forms` 形态 ID 变换匹配**：
   - 收集所有干员主 ID 与 `forms[].id`（去掉 `op:` 前缀，如 `char_002_amiya`、`char_1001_amiya2`）。
   - 将 `baseKey` 规范化：去除前缀 `avg_char_` → `char_`、`avg_` → `char_`（仅当去掉 `avg_` 后能匹配某个干员核心 ID 前缀，且避免误伤 `avg_npc_`）。
   - 支持形态/皮肤后缀匹配（`normalized == opId || normalized.startsWith('${opId}_')`），优先匹配最长前缀（避免 `char_002_amiya` 误吃 `char_002_amiya2`）。
   - 皮肤特殊无下划线变体（如 `char_003_kaltsn07_1`）可按精确白名单或纳入 `editor_art_overrides.json`，不做宽泛子串猜测。
4. **未命中处理**：
   - `personId` 置缺省（JSON 中省略），`kind` 根据键前缀与已有元数据标记为 `'npc'` 或 `'other'`，不生成猜测姓名。

### 4.5 全量脚本扫描统计（`script_scanner.dart`）
复用 `StoryScript.parse` 与 `MediaCatalog.collect` 相同的指令识别规则遍历全部官方脚本，以**单篇剧情（story）为去重单位**统计每个资源键的出场情况（同一篇剧情内出现 10 次只计 `scriptCount += 1`，防止长对话刷榜）：

- **立绘**：收集 `charslot` / `character` / `charactercutin`（及 `interlude type=3` 命中立绘时）的 `name`、`name2`，提取基础键 `MediaCatalog.characterBase(key)`。同时分别记录精确基础键的 `scriptCount`（用于同图双键去重优先级判定）。
- **背景**：收集 `background`、`gridbg`/`verticalbg`/`largebg`（`imagegroup` 按 `/` 拆分）、`interlude type=2`、`avgdisplay`（`style` 为 `bg` 或 `5`）。键统一小写。
- **CG**：收集 `image`、`largeimg`（`cggroup` 按 `/` 拆分）。键统一小写。
- **BGM / 音效**：收集 `playmusic` / `playsound` 的 `key`、`intro`（保留 `$` 变量前缀，小写规范化以与 `story_variables.json` 对齐）。
- **篇章名称聚合**：将脚本路径映射回 `story_review_table` 中的活动/章节中文名（例如「孤星」「第十四章」「叙拉古人」），按该资源在各活动内出现的篇目数降序取前 3 个（`stories`，去重），既控制 JSON 体积又保证代表性。

### 4.6 随包资产 Schema（`assets/editor/material_index.json`）

```json
{
  "schema": 1,
  "version": "a1b2c3d4e5f60718",
  "characterArchiveVersion": "61810f2b61809cc1",
  "thresholds": {
    "commonCharacterMinScripts": 30,
    "commonCharacterTopN": 40,
    "commonBackgroundMinScripts": 20,
    "commonCgMinScripts": 3
  },
  "characterArt": {
    "avg_003_kalts_1": {
      "personId": "op:char_003_kalts",
      "kind": "operator",
      "scriptCount": 142,
      "stories": ["第十四章", "孤星", "巴别塔"]
    },
    "char_003_kalts_1": {
      "personId": "op:char_003_kalts",
      "kind": "operator",
      "scriptCount": 12,
      "stories": ["主线序章"]
    },
    "avg_npc_999_1": {
      "kind": "npc",
      "scriptCount": 6,
      "stories": ["叙拉古人"]
    }
  },
  "backgrounds": {
    "bg_corridor": {
      "scriptCount": 312,
      "stories": ["序章", "第十四章", "孤星"],
      "label": "罗德岛走廊",
      "category": "室内·建筑",
      "aliases": ["走廊", "罗德岛", "corridor", "rhodes island"]
    },
    "bg_wild_a": {
      "scriptCount": 89,
      "stories": ["第一章", "切尔诺伯格"]
    }
  },
  "cgs": {
    "avg_40_01": {
      "scriptCount": 3,
      "stories": ["孤星"]
    }
  },
  "audio": {
    "$m_sys_title": {
      "scriptCount": 25,
      "stories": ["序章"]
    }
  }
}
```

#### 字段与体积控制约定
- `version`：对规范化排序后的内容计算 SHA-256 前 16 位，构建结果完全确定。
- `characterArchiveVersion`：记录构建时所依赖的人物档案 `index.json` 版本号，方便后续排查同步问题。
- 省略空数组和 `scriptCount == 0` 的冗余字段（例如无出场记录的 CG 可存为空对象 `{}` 或紧凑数组），该快照的索引为 593,495 字节，精简目录为 1,720,051 字节，均为未压缩大小。
- `editor_scenes.json` 允许同时为 `backgrounds` 和 `cgs` 提供 `label`、`category`、`aliases`，构建期校验其中的键是否存在于上游资源表，不存在则告警或报错。

---

## 5. 运行时共享语义服务

### 5.1 模块拆分与职责
重构 `lib/story_editor/project/editor_material_index.dart`，从纯静态工具类演进为可加载、可缓存的共享服务：

- **`EditorMaterialIndexData`（不可变数据快照）**：解析 `assets/editor/material_index.json`，持有 `characterArt`、`backgrounds`、`cgs`、`audio` 四个 O(1) Map 及 `thresholds`。
- **`EditorMaterialRepository`（单例/作用域缓存加载器）**：
  - 并行加载 `assets/editor/material_index.json` 与 `CharacterRepository().loadIndex()`，构建完成后的 `EditorMaterialIndex` 实例在创作页会话内复用。
  - 若某一份包内资产异常缺失，平滑降级为轻量兜底实例，不阻断编辑器打开。
- **`EditorMaterialIndex`（查询与索引实例）**：
  - 内部建立 `Map<String, CharacterSummary> _peopleById`（O(1) 查人物），彻底取代原 O(N) 遍历。
  - 提供面向两类调用方的 API：
    1. **单键描述 API（供检查器、时间轴素材箱、编排台复用）**：
       ```dart
       EditorMaterialDetails describe({
         required FieldType type,
         required String key,
         EditorAsset? localAsset,
       });
       ```
       返回 `label`（主语义名）、`subtitle`（副文本，如「出自：孤星 等 4 篇」或差分编号）、`category`、`scriptCount`、`stories`、`personId`、`rawKey`。
    2. **目录视图构建 API（供选择器弹窗使用）**：
       - `buildCharacterGroups(MediaCatalog catalog, Map<String, EditorAsset> local)` → 返回聚合后的一级条目列表（人物组 + 未归属基础键组 + 本地上传）及预建搜索文本。
       - `buildFlatItems(FieldType type, ...)` → 返回背景 / CG / BGM / 音效 / FX 的已排序条目列表及当前有内容的动态分类列表。

### 5.2 运行时增量兼容与 CG 离线兜底
- **立绘 / 背景 / 音频新键**：若 `MediaCatalog` 中出现构建期快照尚未收录的新键，照常展示在列表中，`scriptCount = 0`、`stories = const []`。立绘新键执行一次轻量 `char_`/`avg_` 精确前缀回退匹配，未命中归入「其他」。
- **CG 离线兜底**（改动涉及 `lib/story_editor/preview/editor_preview.dart`）：
  - `EditorPreviewResources.cgImages()` 在联网成功时，返回 `explore` API 键集合与 `material_index.json` 中 `cgs.keys` 的并集。
  - 当离线或 `explore` API 请求失败/超时时，捕获异常并**自动回退返回 `material_index.json` 的静态 `cgs.keys`**（仅在两者皆不可用时才显示错误提示），并附一条非阻断提示（如「离线模式：仅显示内置 CG 目录」）。

### 5.3 同图双键去重与旧键定位兼容
同一人物（`personId` 相同）名下可能同时存在 `char_*` 和 `avg_*` 两个基础键，甚至其差分解析出完全相同的 `(body, face, faceRect)`：

1. **去重粒度与签名**：
   - 在构建人物的二级「形象（基础键）」与「差分」列表时，通过 `MediaCatalog.character(variantKey)` 计算每个差分的图片签名：
     `artSignature = (art.body.toString(), art.face?.toString() ?? '', art.faceRect)`。
   - 对两个基础键，如果其有效差分签名集合完全一致（或同一基础键内存在重复签名差分），触发折叠去重。
2. **保留键优先级**：
   - 比较两者的 `scriptCount`：保留 `scriptCount` 更高者。
   - `scriptCount` 相等时：优先保留 `avg_*` 前缀键（官方剧本主流写法）；同前缀按字典序稳定保留。
   - 在被保留条目上记录 `foldedKeys: Set<String>`（保存被折叠掉的等价键）。
3. **旧键定位与回显兼容**：
   - 打开立绘选择器传入 `widget.current`（例如已有剧本里的 `char_003_kalts_1#2`）时：
     - 先直接匹配可见差分键；若未命中，则匹配 `foldedKeys` 或同 `artSignature` 的可见差分。
     - 自动定位到对应人物 → 对应形象胶囊 → 高亮该差分，并在二级页顶部温和提示当前已选旧键（不自动篡改，只有用户点击新差分时才替换）。
   - 在检查器与素材箱中，`describe(FieldType.character, 'char_003_kalts_1#2')` 直接查 `characterArt['char_003_kalts_1']` 拿到 `op:char_003_kalts`，回显为「凯尔希 · 表情 2」，不受去重影响。

### 5.4 检查器与时间轴素材箱的语义名回显
- **属性检查器（`lib/story_editor/panels/editor_inspector.dart`）**：
  - 媒体字段选择按钮/展示区：主文本显示 `details.label`（如「凯尔希 · 表情 2」「罗德岛走廊」），副文本或 tooltip 显示原始规范键（如 `avg_003_kalts_1#2`、`bg_corridor`）。若用户手动编辑文本框，仍编辑规范键本身。
- **时间轴素材箱（`lib/story_editor/timeline/editor_timeline_materials.dart`）**：
  - `TimelineMaterial` 芯片标签优先显示语义短名（如「凯尔希 #2」「罗德岛走廊」），右键菜单标题与 tooltip 同时展示语义名与原始规范键；「复制素材键名」仍复制原始规范键。
- 编排台卡片与轨道色块在阶段一不强制大改，因共享服务已就绪，后续可按需接入。

---

## 6. 选择器信息架构与交互规范

所有界面改造集中在 `lib/story_editor/panels/editor_materials.dart`，严格使用 `AkDialog`、`AkSearch`、`AkChip`、`AkCard`、`AkListItem`、`AkIconButton`、`AkSelect`、`AkNotice`、`AkSpinner`。

### 6.1 立绘选择器：两级导航

#### 一级视图（人物与未归属基础键列表）
- **顶部工具区**：
  - 搜索框（`AkSearch`）：提示文案「搜索人物名、别名、阵营、活动或资源键」。
  - 分类胶囊栏（`AkChip`）：`全部 / 常用 / 干员 / NPC·敌人 / 本地上传 / 其他`。
    - 「常用」判定：`group.totalScriptCount >= thresholds.commonCharacterMinScripts`（默认 30）或处于按频次排名的前 `commonCharacterTopN`（默认 40）位。
    - 「干员」：`person.isOperator == true`（覆盖全阵营，不再局限于罗德岛）。
    - 「NPC·敌人」：`person.kind == 'npc' || person.kind == 'enemy'`，或未归属但 `kind == 'npc'` 且已收拢的条目归「其他」（未归属全部归「其他」，避免「NPC·敌人」混入大量无名条目）。
- **条目聚合与排序**：
  - 已归属人物：按 `personId` 聚合成 1 张一级卡片；排序权重 = 名下所有基础键 `scriptCount` 之和（按篇目去重近似求和）。
  - 未归属基础键（~876 个）：每个基础键收拢为 1 张一级卡片（不再展开其差分），在「全部」中按自身 `scriptCount` 与已命名人物统一降序排序；同频次时已命名人物排在未归属键之前，再按名称排序。
  - 本地上传立绘：置顶（或归「本地上传」分类），点击直接选中返回，无二级页。
- **一级卡片信息布局**（保持紧凑网格，每页 24 条，当前快照共 70 页）：
  - 缩略图：该人物最高频基础键的首差分缩略图（走合成缩略图通道）。
  - 主标题：人物中文名（未归属则显示 `readableKey(baseKey)`）。
  - 副信息行：类别/阵营小标签（如「罗德岛」「企鹅物流」「NPC」）+ 形象/差分计数（如「3 形象 · 28 差分」或「12 差分」）；未归属键副信息显示高频出场篇章（如「出自：叙拉古人」）。
  - 选中态：若 `widget.current` 属于该人物/基础键，卡片显示选中边框并置顶或提供「定位当前」快捷入口。

#### 二级视图（选中某人物/未归属卡片进入）
- **顶部导航栏**：
  - 左侧：`AkIconButton(Icons.arrow_back)` 返回一级列表（保留一级列表的搜索词、分类与页码状态）。
  - 中部：当前人物中文名 + 阵营/类别标识 + 当前形象基础键（次要字号）。
  - 右侧：若存在「无素材 / 清除」需求，保留快捷清除入口。
- **形象/服装切换胶囊栏**（当该人物去重后拥有 ≥ 2 个基础键时显示，单形象时隐藏）：
  - 横向滚动的 `AkChip` 列表，按各基础键 `scriptCount` 降序排列。
  - 标签格式：`形象 1 (15)`、`形象 2 (8)`（若该基础键对应干员特定异格形态，优先显示形态名如 `升变·近卫 (12)`），tooltip 显示原始基础键与高频出场篇章。
  - 切换形象胶囊仅刷新下方差分网格，零网络阻塞。
- **差分网格**：
  - 展示当前选中基础键的全部有效差分（含基础默认形态与 `#index$body` / `@alias` 差分）。
  - 每张差分卡片：
    - 缩略图：`face_overlay` 离屏合成后的清晰表情缩略图（详见第 7 节）。
    - 主标题：`表情 N`（若上游存在 `alias`，显示 `表情 N · alias`，如 `表情 3 · shy`）。
    - 副标题：规范后缀或完整规范键（如 `#3`、`#5$2`、`@shy`）。
  - 点击任意差分卡片即 `Navigator.pop(context, (variantKey, null))` 返回规范键。

#### 列表性能保障
- 取消在 `build()` 中反复构造和过滤 15,600 条记录。
- 在 `_load()` 完成后一次性构建一级列表缓存；仅当 `query` 或 `category` 变化时，对预建搜索文本的一级条目执行过滤。

### 6.2 背景 / CG / BGM / 音效 / FX 选择器
- **排序**：
  - 背景、CG、BGM、音效默认按构建期 `scriptCount` 降序排列；同频次时有人工场景名者优先，再按名称字典序排列。
  - 「常用」分类由 `thresholds` 动态判定（背景 `scriptCount >= 20` 且排除 `纯色·光效`；CG `scriptCount >= 3`），移除硬编码 `_commonScenes`。
- **动态分类与空分类隐藏**：
  - 背景/CG 预设分类：`['全部', '常用', '室内·建筑', '城邦·街景', '自然·野外', '废墟·战场', '纯色·光效', '本地上传', '其他']`。
  - 渲染分类胶囊前统计各分类在当前完整数据集中的条目数：对细分场景分类（`室内·建筑`、`城邦·街景`、`自然·野外`、`废墟·战场`、`纯色·光效` 等），**仅当条目数 > 0 时显示**，避免初期出现大量空标签。随包全量背景（1,108 条）的 `category` 由离线视觉复核填入 `tool/data/editor_scenes.json`，未核实中文场景名仍留空不猜测。
- **卡片与列表展示**：
  - **背景 / CG 卡片**：
    - 主标题：有人工 `label` 显示中文场景名，否则显示 `readableKey(key)`。
    - 副标题：有 `stories` 时显示「出自：\<篇章 1\>、\<篇章 2\> 等 N 篇」（单篇显示「出自：\<篇章 1\>」），末尾或 tooltip 附原始键。
  - **BGM / 音效列表行**：
    - 主标题：变量名与路径摘要（保留现有试听按钮与 macOS OGG 提示）。
    - 副标题：若有 `stories`，前置显示「出自：\<篇章\> 等 N 篇 · \<原始路径\>」。
- **搜索**：背景、CG、BGM 均同时匹配人工场景名、人工别名、出场活动/篇章名与原始键。

### 6.3 窄屏与交互细节
- 对话框尺寸继续复用 `AkDialog(size: AkDialogSize.lg)`，二级视图的形象胶囊栏与差分网格在窄屏下自动换行/横向滚动，不产生水平溢出。
- 打开立绘选择器时，若 `widget.current` 非空且非 `char_empty`：一级列表高亮对应人物，并在顶部提供「直达当前角色差分」快捷按钮（避免每次点开改表情都要重新搜人）。

---

## 7. `face_overlay` 离屏缩略图合成与缓存设计

### 7.1 坐标系核实
根据 `lib/story_player/ui/stage_painter.dart:1107-1119` 与 `1429-1438` 的现有舞台绘制实现：
- `CharacterArt.faceRect` 直接定义在 **`body` 原图像素坐标系**中（左上角 `(0, 0)`，单位为 `body` 原图像素）。
- 因此在将 `body` 等比缩放到目标缩略图宽度 `W = 240`（比例 `s = W / body.width`，高度 `H = (body.height * s).round()`）时，`face` 只需绘制到：
  ```dart
  Rect.fromLTWH(
    faceRect.left * s,
    faceRect.top * s,
    faceRect.width * s,
    faceRect.height * s,
  )
  ```

### 7.2 合成流水线与生命周期安全
在 `lib/story_editor/preview/editor_preview.dart`（`EditorPreviewResources`）中扩展缩略图加载通道，替换选择器中直接 `loadBytes + Image.memory` 原图解码的做法：

1. **统一缩略图缓存键**：
   - 背景/CG：`(kind: 'bg'|'cg', key: normalizedKey)`
   - 立绘：`(kind: 'char', body: art.body, face: art.face, rect: art.faceRect)` —— 注意按解析后的 URI 与 `faceRect` 做键，确保不同键指向同一图时直接复用缓存。
2. **`body` 共享解码池（短生命周期）**：
   - 维护一个小型 `body` 原始 `ui.Image` 缓存（如最多保留最近 4 个 `body` URI，切换人物或关闭选择器时释放）。
   - 当用户进入某角色的二级差分页（15 个 `face_overlay` 表情共用同一 `body`）时，`body` 只下载和解码 **1 次**，后续 14 个差分仅并发拉取体积很小的 `face` 图片（通常仅几 KB–几十 KB）。
3. **离屏合成与安全输出**：
   - 使用 `ui.PictureRecorder` + `Canvas` 将 `body` 缩放绘制到 `W × H`（宽 240px），再叠加 `face` 到按 `s` 缩放后的 `faceRect`。
   - 调用 `picture.toImage(W, H)` 得到合成后的降采样 `ui.Image`，转码为 `Uint8List`（`toByteData(format: ui.ImageByteFormat.png)`）并立即 `dispose()` 临时 `ui.Image` 与 `face` `ui.Image`，包装为 `MemoryImage(pngBytes)` 存入现有 LRU 缓存（建议将 `_maxThumbnails` 从 64 提升至 128）。
   - **采用 PNG 字节 + `MemoryImage` 而非直接缓存 `ui.Image` 的原因**：彻底避免 LRU 淘汰或页面重建时 `ui.Image.dispose()` 与 Flutter 渲染管线并发导致的悬空 GPU 纹理崩溃。
4. **懒加载与并发节流**：
   - 二级差分网格使用 `GridView.builder`（或按可见卡片触发加载），仅解码视口内卡片；对同时进行的离屏合成做并发上限控制（如最多 4 个并发），防止一次翻页阻塞 UI 线程。
   - 若 `face` 下载失败，优雅降级为仅显示 `body` 缩略图，不显示破图图标。

---

## 8. 两阶段实施路线图与验收标准

### 8.1 阶段一：核心能力一次落地（立绘两级选择器 + 四类素材语义索引）

#### 实施清单与受影响文件

| 步骤 | 目标文件 | 核心改动 |
| --- | --- | --- |
| 1. 构建工具与随包资产 | `tool/editor_materials/build.dart`、`character_mapper.dart`、`script_scanner.dart`、`tool/data/editor_scenes.json`、`tool/data/editor_art_overrides.json`、`assets/editor/material_index.json`、`pubspec.yaml` | 实现确定性构建器，扫描脚本产出四类素材频次、出场篇章与立绘归属映射，随包注册资产 |
| 2. 共享语义服务 | `lib/story_editor/project/editor_material_index.dart` | 重构为 O(1) 内存索引 + 预建搜索词 + 同图双键去重与旧键匹配 + 动态分类统计 |
| 3. 缩略图合成与 CG 兜底 | `lib/story_editor/preview/editor_preview.dart` | 实现 `face_overlay` 离屏 240px 合成与 `body` 复用缓存；`cgImages()` 增加离线回退静态列表 |
| 4. 选择器重构 | `lib/story_editor/panels/editor_materials.dart` | 立绘两级导航、形象切换胶囊、直达当前角色、背景/CG/BGM 频次排序与篇章展示、隐藏空分类 |
| 5. 编辑器回显接入 | `lib/story_editor/panels/editor_inspector.dart`、`lib/story_editor/timeline/editor_timeline_materials.dart` | 媒体字段与素材箱芯片接入 `EditorMaterialIndex.describe` 显示语义名，保留原始键 tooltip |
| 6. 文档同步 | `docs/story-editor.md`、`docs/code-structure.md` | 同步更新「素材与预览」章节与目录导航 |

#### 阶段一验收标准
- **覆盖率与准确性**：
  - `avg_*` 干员立绘归属覆盖率 ≥ 94%，已知例外键通过覆盖表 100% 命中。
  - `assets/editor/material_index.json` 离线复现构建两次产出字节级一致（`version` 相同），无悬空 `personId`。
- **交互与兼容**：
  - 立绘一级列表页数由 650 页降至 < 80 页，搜索「凯尔希」「kalts」「罗德岛」「孤星」「avg_003_kalts_1」均能准确命中。
  - 进入立绘二级页，多形象角色显示切换胶囊，单形象隐藏胶囊；`face_overlay` 表情缩略图肉眼可区分不同表情。
  - 对已有 `char_003_kalts_1#2` 指令打开选择器，能正确定位到凯尔希对应形象与差分并高亮；确认后写入剧本的仍为规范键。
  - 断网环境下打开立绘、背景、CG 选择器均可正常展示并按频次排序，不报致命目录错误。
  - 检查器与时间轴素材箱正确显示语义名，右键复制键名仍复制原始规范键。
- **自动化验证**：
  - 新增 `test/tool/editor_materials_tool_test.dart`（归属优先级、覆盖表校验、双键去重、脚本频次去重、确定性哈希）。
  - 新增/更新 `test/story_editor/story_editor_material_index_test.dart` 与 `test/story_editor/editor_material_picker_test.dart`、`editor_material_preview_test.dart`、`editor_material_labels_test.dart`（两级切换、旧键回定位、篇章搜索、空分类隐藏、CG 离线回退）。
  - 运行 `flutter analyze --fatal-infos` 与 `flutter test test/story_editor/ test/tool/` 全部通过；核对无违规 Material 控件。

### 8.2 人工复核与后续维护

1. 首次运行 `dart run tool/editor_materials/build.dart --export-candidates`，补齐本地缓存并生成索引。已有完整缓存时可加 `--offline`。使用 `--refresh` 时会重新下载上游表、CG 清单和剧情脚本。
2. 在 `build/editor_materials/` 查看 `report.json`，核对脚本数量、归属覆盖率、冲突键和闲置覆盖项。`scene_candidates.csv` 包含场景预览地址和已有分类，`bgm_stories.csv` 包含音频变量、路径和出处，`expression_candidates.csv` 包含原始差分、已有别名与图片地址。CSV 仅供复核，不会自动成为搜索词。
3. 将确认的立绘归属写入 `tool/data/editor_art_overrides.json`。例如，`avg_doc_1` 指向博士，过场图 `avg_6d5_1` 用 `null` 明确排除。将确认的背景和 CG 名写入 `tool/data/editor_scenes.json`。不要猜测未核实的名称。
4. 执行 `dart run tool/editor_materials/build.dart --offline`，核对两份 JSON 的变化并运行 `flutter analyze --fatal-infos` 和 `flutter test test/story_editor/ test/tool/`。更新人物档案时同步核对 `characterArchiveVersion` 和归属冲突。

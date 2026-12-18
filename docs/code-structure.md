# 代码目录与测试导航

本文记录本次目录整理后的模块边界与测试入口。目录调整不改变 package name、应用 ID 或运行时行为。

## 应用模块

- `lib/app/app.dart`：应用入口与应用级装配。
- `lib/app/theme/`：主题、动效和通用展示组件。
- `lib/app/home/`：剧情馆入口、首页素材与设置页。
- `lib/app/character/`：人物档案与人物剧情回放。
- `lib/app/cache/`：缓存任务与缓存管理页。
- `lib/app/export/`：剧情素材导出与音频预览。
- `lib/app/update/`：更新逻辑及 IO/Web 条件实现。

## 剧情编辑器模块

- `lib/story_editor/story_editor_page.dart`：编辑器页面编排入口。
- `lib/story_editor/project/`：作品模型、PRTS 包与素材索引。`editor_material_index.dart` 提供检索与回显，`editor_material_groups.dart` 负责立绘分组和差分定位。
- 编辑器页面按 `part` 分为 `story_editor_page_widgets.dart`（界面构建）、`story_editor_project_flows.dart`（作品列表与导入/导出流程）、`story_editor_page_navigation.dart`（导航与时间线）、`story_editor_page_command_selection.dart`（指令选择与批量操作）和 `story_editor_page_project_editing.dart`（幕/分镜/剧本编辑）；页面状态与生命周期仍由入口文件管理。
- `lib/story_editor/export_video/`：桌面端（FFmpeg）与 Android（原生 `MediaCodec` + `MediaMuxer`，配合 `android/.../VideoExportChannel.kt`）视频导出配置、离线音轨记录与浮点混音、导出流水线及界面。
- `lib/story_editor/platform/`：文件选择、存储及平台条件实现。
- `lib/story_editor/preview/`：编辑器预览资源、随包与在线目录合并、表情缩略图合成及缓存。
- `lib/story_editor/timeline/`：时间线模型、视图与素材操作。
- `lib/story_editor/panels/`：检查器、素材、结构及导入面板。
- `lib/story_editor/workspaces/`：演出台、编排台与剧本台。

## 素材索引构建

- `tool/editor_materials/` 扫描剧情、关联人物并导出复核表。`tool/data/editor_art_overrides.json` 和 `tool/data/editor_scenes.json` 保存人工复核结果。
- `assets/editor/` 保存随包的 `material_index.json` 和 `media_catalog.json`。构建、验收和更新方式见[素材语义索引](editor-material-semantics.md)。

## 测试导航

- `test/helpers/`：跨测试复用的内存缓存、运行时与编辑器存储替身。
- `test/app/`：应用入口、设置、缓存、人物和导出界面测试。
- `test/story_editor/`：编辑器作品模型、平台、预览和工作区测试。
- `test/story_player/data/`：资源目录、缓存、媒体目录与作品仓库测试。
- `test/story_player/runtime/`、`ui/`、`fx/`：运行时、界面、特效测试。
- `test/tool/`：人物索引、编辑器素材索引与 CSV 导出测试。

运行 `flutter analyze` 和 `flutter test` 检查静态分析及完整测试套件。编辑器目录调整后还应人工验证创建作品、保存草稿并重新打开；自动化测试不替代该持久化烟测。

## 阶段 0 基线

整理前记录：`flutter analyze` 通过；`flutter test` 为 507 passed、3 skipped、2 failed（512 项）。两个失败已在整理前出现，分别涉及编辑器导航历史恢复和编排台播放头/拖放撤销；整理后须比较失败项与总测试数量，不能通过删除或弱化断言消除既有失败。

阶段 1 的测试文件拆分应保持原有断言和覆盖范围。重复的设置页用例仅可合并重复断言，保留清缓存回调等独有行为验证。

阶段 2 的应用与编辑器文件移动须同步更新 Dart 导入以及文档链接；不移动应用入口和编辑器页面入口，不改变用户可见行为。

## 当前限制

本轮没有新增 CI 测试门禁：现有基线包含两个已知失败，直接把完整套件设为必过会使工作流持续失败。CI 门禁应在基线失败被独立修复后另行评估。


## 阶段 2 回归记录

迁移后 `flutter analyze` 通过；完整 `flutter test` 共 512 项，506 passed、3 skipped、3 failed。导航历史恢复和编排台拖放撤销两项与阶段 0 基线相同；另有“常驻播放遇选项沿默认分支推进，不卡在选项等待”失败（预期 `选哪个？`，实际 `选定之后`），单独运行仍可复现。当前未改动播放器/编辑器业务逻辑，因此不能据此归因于目录迁移；需后续独立排查。阶段 1 曾观察到的播放器布局点击测试失败未在本次完整运行中出现，说明有测试波动风险。


## 阶段 3–5 结构优化

阶段 3 将 `story_editor_page.dart` 的页面构建、作品流程、导航/时间线、指令选择和项目/剧本编辑拆到同目录 `workspaces/` 的 part 文件；状态、生命周期与入口编排仍留在页面主体。阶段 4 将 `StoryEngine` 内置场景、人物和浮层指令处理器拆到三个 `part` 文件，注册表和执行引擎主体仍留在 `story_engine.dart`。

阶段 5 不预拆以下稳定大文件，只在具体需求触及时再评估职责拆分：`lib/app/home/story_launcher.dart`、`lib/story_player/ui/story_player.dart`、`lib/story_editor/workspaces/editor_stage.dart`、`lib/story_player/ui/stage_painter.dart`、`lib/app/export/story_export_page.dart`、`lib/story_editor/workspaces/editor_board.dart`、`lib/story_editor/project/editor_project.dart`、`lib/app/home/settings_page.dart`。

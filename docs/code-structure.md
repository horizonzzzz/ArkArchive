# 代码目录与测试导航

本文记录本次目录整理后的模块边界与测试入口。目录调整不改变 package name、应用 ID 或运行时行为。

## 应用模块

- `lib/app/app.dart`：应用入口与应用级装配。
- `lib/app/theme/`：主题、动效和通用展示组件。
- `lib/app/home/`：剧情馆入口、首页素材与设置页。
- `lib/app/character/`：人物档案与人物剧情回放。
- `lib/app/cache/`：缓存任务与缓存管理页。
- `lib/app/export/`：剧情素材导出与音频预览。
- `lib/app/update/`：更新逻辑、下载路径与平台文件操作。

## 剧情编辑器模块

- `lib/story_editor/story_editor_page.dart`：编辑器页面编排入口。
- `lib/story_editor/project/`：作品模型、PRTS 包与素材索引。`editor_material_index.dart` 提供检索与回显，`editor_material_groups.dart` 负责立绘分组和差分定位。
- 编辑器页面按 `part` 分为 `story_editor_page_widgets.dart`（界面构建）、`story_editor_project_flows.dart`（作品列表与导入/导出流程）、`story_editor_page_navigation.dart`（导航与时间线）、`story_editor_page_command_selection.dart`（指令选择与批量操作）和 `story_editor_page_project_editing.dart`（幕/分镜/剧本编辑）；页面状态与生命周期仍由入口文件管理。
- `lib/story_editor/export_video/`：桌面端（FFmpeg）与 Android（原生 `MediaCodec` + `MediaMuxer`，配合 `android/.../VideoExportChannel.kt`）视频导出配置、离线音轨记录与浮点混音、导出流水线及界面。
- `lib/story_editor/platform/`：系统文件选择与本地草稿存储。
- `lib/story_editor/preview/`：编辑器预览资源、随包与在线目录合并、表情缩略图合成及缓存。
- `lib/story_editor/timeline/`：时间线模型、视图与素材操作。
- `lib/story_editor/panels/`：检查器、素材、结构及导入面板。
- `lib/story_editor/workspaces/`：演出台、编排台与剧本台。
- `lib/story_editor/shared/`：手动编辑、内置助手与桌面 MCP 共用的编辑事务内核（稳定引用表与 `EditorActiveContext`、`CommandCatalog`、`EditorPatch`、单写多读与接管/防跨批次覆盖撤销/音频特征预览/合并交付的 `EditorWorkspaceService`，以及按作品隔离的 `AgentSessionStore` 原子 JSON 存储）。
- `lib/story_editor/tools/`：内置对话助手与桌面 MCP 共用的单一工具注册表（`StoryEditorToolRegistry`）、统一执行器（`StoryEditorToolExecutor`）与共享创作提示词（`mcpStoryEditingInstructions`）。
- `lib/story_editor/mcp/`：桌面端本机 Streamable HTTP MCP `2025-11-25` 服务端（`McpHttpServer`，免令牌回环访问 + Host/Origin 校验 + 版本协商）、按作品授权/会话/目录白名单管理引擎（`McpAuthManager`）、宿主适配契约（`McpHostAdapter`）及编辑器实时协调控制器（`EditorMcpHostController`）。
- `lib/story_editor/preview_runner/`：独立离屏试播与验证服务（`StoryPreviewService` 执行轨迹/关键帧采样/静帧去重/拼图/`evidenceRead`/硬条件判定，以及 `AudioFeatureExtractor` 结构化声学特征分析）。
- 模块边界：`StoryEngineObserver` 定义在 `lib/story_player/runtime/story_engine_observer.dart`，`aiSettingsRecordUri` 与清空缓存保留规则位于 `lib/story_player/data/asset_store.dart`；`lib/story_player/` 不引用 `lib/story_editor/`。
- `lib/story_editor/agent/`：AI 创作助手完整模块——设置与安全密钥存储（`AiSettingsRepository`、`AiSecretStore`、`AiEndpointValidator`）、基于 `dartantic_ai` 的受控对话模型适配层（`chat_model_adapter.dart`，含同源/禁重定向、兼容 SSE 规范化及 `displayKind`/`turnId` 展示语义）、外层循环控制器（`builtin_agent_controller.dart`，含轮次钩子、`attachment_usage_propose` 与官方素材默认检索）、编辑器桥接控制器（`editor_agent_bridge.dart`，负责实时直改同步、活动条聚合、附件透传与官方素材注入）、OpenAI 兼容文生图/参考图生图服务（`ImageGenService` 强二次确认与安全重定向下载）、立绘边缘连通纯色去底（`sprite_matting.dart`）、基于 `markdown` GFM AST 的受控渲染组件（`agent_markdown.dart`）以及全量 `Ak*` 界面组件（`sprite_matting_dialog.dart`、`image_proposal_card.dart`、`attachment_usage_proposal_card.dart`、`agent_chat_panel.dart`、`ai_settings_panel.dart`）。

## 素材索引构建

- `tool/editor_materials/` 扫描剧情、关联人物并导出复核表。`tool/data/editor_art_overrides.json`、`tool/data/editor_art_shared.json` 和 `tool/data/editor_scenes.json` 保存人工复核结果。
- `assets/editor/` 保存随包的 `material_index.json` 和 `media_catalog.json`。构建、验收和更新流程由 `tool/editor_materials/` 维护。

## 测试导航

- `test/helpers/`：跨测试复用的内存缓存、运行时与编辑器存储替身。
- `test/app/`：应用入口、设置、缓存、人物和导出界面测试。
- `test/story_editor/`：编辑器作品模型、平台（含 `platform/editor_file_picker_test.dart`）、预览、工作区、V2 响应布局与统一撤销测试（`story_editor_v2_layout_test.dart`），以及 `shared/`（共享事务、共享工具执行器与会话存储）、`mcp/`（MCP 鉴权、Streamable HTTP 协议与编辑器全链路集成测试）、`preview_runner/`（离屏试播与声学特征）、`agent/`（AI 设置、MCP 配置与组件、生图与附件用途升级确认、Markdown 渲染、立绘去底、对话面板与桥接集成）。
- `test/story_player/data/`：资源目录、缓存、媒体目录与作品仓库测试。
- `test/story_player/runtime/`、`ui/`、`fx/`：运行时、界面、特效测试；`runtime/story_engine_observer_test.dart` 覆盖执行观察者。
- `test/tool/`：人物索引、编辑器素材索引与 CSV 导出测试。

运行 `flutter analyze` 和 `flutter test` 检查静态分析及完整测试套件。编辑器目录调整后还应人工验证创建作品、保存草稿并重新打开；自动化测试不替代该持久化烟测。

## 阶段 0 基线

整理前记录：`flutter analyze` 通过；`flutter test` 为 507 passed、3 skipped、2 failed（512 项）。两个失败已在整理前出现，分别涉及编辑器导航历史恢复和编排台播放头/拖放撤销；整理后须比较失败项与总测试数量，不能通过删除或弱化断言消除既有失败。

阶段 1 的测试文件拆分应保持原有断言和覆盖范围。重复的设置页用例仅可合并重复断言，保留清缓存回调等独有行为验证。

阶段 2 的应用与编辑器文件移动须同步更新 Dart 导入以及文档链接；不移动应用入口和编辑器页面入口，不改变用户可见行为。

## 阶段基线与 CI 现状

阶段 0 基线的两个已知失败已独立处理；`.github/workflows/build.yml` 的 `check` job 现执行 `flutter analyze` 与 `flutter test`，所有平台构建与发布任务依赖它。阶段 0 的失败数字仅作历史基线。


## 阶段 2 回归记录

迁移后 `flutter analyze` 通过；完整 `flutter test` 共 512 项，506 passed、3 skipped、3 failed。导航历史恢复和编排台拖放撤销两项与阶段 0 基线相同；另有“常驻播放遇选项沿默认分支推进，不卡在选项等待”失败（预期 `选哪个？`，实际 `选定之后`），单独运行仍可复现。当前未改动播放器/编辑器业务逻辑，因此不能据此归因于目录迁移；需后续独立排查。阶段 1 曾观察到的播放器布局点击测试失败未在本次完整运行中出现，说明有测试波动风险。


## 阶段 3–5 结构优化

阶段 3 将 `story_editor_page.dart` 的页面构建、作品流程、导航/时间线、指令选择和项目/剧本编辑拆到同目录 `workspaces/` 的 part 文件；状态、生命周期与入口编排仍留在页面主体。阶段 4 将 `StoryEngine` 内置场景、人物和浮层指令处理器拆到三个 `part` 文件，注册表和执行引擎主体仍留在 `story_engine.dart`。

阶段 5 不预拆以下稳定大文件，只在具体需求触及时再评估职责拆分：`lib/app/home/story_launcher.dart`、`lib/story_player/ui/story_player.dart`、`lib/story_editor/workspaces/editor_stage.dart`、`lib/story_player/ui/stage_painter.dart`、`lib/app/export/story_export_page.dart`、`lib/story_editor/workspaces/editor_board.dart`、`lib/story_editor/project/editor_project.dart`、`lib/app/home/settings_page.dart`。

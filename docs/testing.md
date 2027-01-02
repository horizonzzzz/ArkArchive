# 测试编写规范

本文规定本仓库后续新增、修改与清理测试用例时的组织方式、反冗余约束、公共 helper 复用规则及回归红线，适用于所有 Dart/Flutter 测试与相关维护脚本测试。`.github/workflows/build.yml` 中的 `check` job 会在推送与 PR 时依次运行 `dart tool/build_assets.dart --verify-only`、`flutter analyze` 和 `flutter test`，所有平台构建与发布任务都依赖该门禁通过。

资源变更可先运行 `flutter test --no-pub test/tool/asset_pipeline_test.dart test/tool/asset_remote_verify_test.dart test/tool/asset_query_contract_test.dart`，覆盖快照和回滚、模拟网络响应、真实随包索引到共享工具的逐条读回。统一构建通过 `ARK_ASSET_STAGE` 指向暂存目录。实网探测使用[独立工作流](../.github/workflows/asset-health.yml)，不依赖普通测试开启联网开关。

## 1. 文件组织与新增约束

- **禁止为微修新建碎片文件**：修复单个小 bug、调整字段或补充小特性时，优先在对应模块的既有测试文件中追加或扩展用例，并放入语义匹配的 `group()`；不要新建十几到几十行的孤立 `*_test.dart`。
- **禁止使用迭代编号命名**：文件名、分组名和用例标题不要带阶段名或手工序号（如 `phase3`、`50.`、`51.`），避免后续插队导致重号或语义失真。
- **按领域拆分大文件**：单文件覆盖多个独立子域且明显膨胀时，按业务子域拆为职责清晰的中等文件（参考 `test/story_editor/agent/` 下的 `builtin_agent_controller_test.dart`、`builtin_agent_image_proposal_test.dart`、`builtin_agent_session_history_test.dart`、`builtin_agent_asset_tools_test.dart`）。
- **保持目录约定一致**：
  - 备份相关测试统一放在 `test/app/backup_*_test.dart`，不再新建平行的 `test/app/backup/` 目录。
  - 需联网或真实外部模型的测试统一以 `*_live_test.dart` 命名，默认跳过并通过环境变量或 `--dart-define` 显式开启（现有：`test/app/cache_audio_live_test.dart`、`test/story_player/reference_live_test.dart`、`test/story_editor/agent_eval/agent_eval_live_test.dart`）。
  - 模块级特殊测试要求以对应维护文档为准（如 `docs/story-player.md`、`docs/story-export.md`、`docs/settings-and-updates.md`、`docs/story-library.md`）。

## 2. 用例编写与反冗余原则

- **区分 `test` 与 `testWidgets`**：没有 `tester.` 交互的纯逻辑用例必须使用 `test()`，禁止误标为 `testWidgets()`。
- **分组与标题一致**：新增用例必须归入正确语义的 `group()`，不得顺手追加到无关分组末尾。断言内容变更时同步更新标题，避免出现“标题声称验证 A、实际断言 B 缺失”的漂移。
- **优先表驱动/参数化**：多组协议、URL/SSRF 规则、阈值边界、错误码或断点尺寸共用一套执行逻辑，使用表驱动或循环覆盖，不要复制整段用例。
- **避免跨层重复覆盖**：底层单测已锁定的状态机、解析或算法边界，在上层桥接或 UI 测试中只验证接线、状态映射与交互结果，不重复搭建整套底层场景。
- **优先使用内存替身与 `MockClient`**：仅在必须验证真实 HTTP 传输行为（如流式请求在途取消、302 重定向、下载重试）时启动本地 `HttpServer`。
- **控制页面挂载成本**：纯组件行为直接挂载目标组件；仅布局约束或跨组件联动回归才挂载完整页面（如 `StoryPlayer`、`StoryEditorPage`），避免在同一文件内反复整页泵入。
- **断言稳健且真实有效**：
  - 不对大段中文文案做脆弱原句匹配，优先断言错误码、状态字段、协议标识或关键结构。
  - 核对测试辅助函数的时间与度量单位（如毫秒 vs 秒），避免因推进时间不足导致两端停在初始状态形成虚假通过。
  - 禁止通过删除、弱化或跳过断言来消除失败。
- **格式规范**：测试文件保持 LF 换行，提交前无尾随空白（可通过 `git diff --check` 检查）。

## 3. 公共测试 Helper 复用

新增测试前先检查以下共享替身与工厂函数，不要在测试文件内重复粘贴 Fake、主题包装壳或夹具；同类样板跨 2 个以上文件复用时，抽回对应 helper 文件。

| 文件 | 主要提供内容 | 适用范围 |
| --- | --- | --- |
| [`test/helpers/memory_cache.dart`](../test/helpers/memory_cache.dart) | `MemoryCache`（含共享层 `sizeOf(uri, story: null)` 语义）、`AbortAwareClient`、`FailingCache`、`FailingDeleteCache` | 缓存、仓库与网络异常测试 |
| [`test/helpers/backup_fakes.dart`](../test/helpers/backup_fakes.dart) | `MemoryBackupSecretStore`、`MemoryBackupEditorStorage`、`MemoryBackupRemoteClient`、`FailingMemoryCache`、`allScopeBackupConfig` | 备份协议、服务、GC 与设置测试 |
| [`test/helpers/story_index_fixtures.dart`](../test/helpers/story_index_fixtures.dart) | `MemoryStoryIndexReader`、`openTestStorySearchEngine` | 设定查询、全文检索与右键菜单测试 |
| [`test/helpers/editor_storage_fake.dart`](../test/helpers/editor_storage_fake.dart) | `EditorStorageFake` | 编辑器存储与草稿测试 |
| [`test/helpers/story_editor_fixtures.dart`](../test/helpers/story_editor_fixtures.dart) | `pumpStoryEditor` | 编辑器页面挂载测试 |
| [`test/helpers/engine_harness.dart`](../test/helpers/engine_harness.dart) | `EngineHarness` | 剧情播放引擎与演出测试 |
| [`test/helpers/fake_story_video.dart`](../test/helpers/fake_story_video.dart) | `FakeStoryVideo` | 剧情视频指令与播放测试 |
| [`test/helpers/update_fixtures.dart`](../test/helpers/update_fixtures.dart) | `releaseBody`、`TestUpdateStore` | 应用更新检查与下载测试 |
| [`test/story_editor/shared/test_helpers.dart`](../test/story_editor/shared/test_helpers.dart) | `sampleProject`、`pngBytes`、`FakeWorkspaceRepository`、`FakePreviewFrameRenderer` | 编辑器共享层与试播测试 |
| [`test/story_editor/agent/agent_core_test_helpers.dart`](../test/story_editor/agent/agent_core_test_helpers.dart) | `createTestSettingsRepository`、`FakeChatModelAdapter`、`AgentTestEnv`、`openAgentTestEnv`、`agentToolMessages`、`decodedAgentToolMessages`、`RetryDownloadServer`、`startRetryDownloadServer`（重导出 `FakePreviewFrameRenderer`） | Agent 核心控制器、工具与集成测试 |
| [`test/story_editor/agent/agent_ui_test_helpers.dart`](../test/story_editor/agent/agent_ui_test_helpers.dart) | `kTinyPngBytes`、`buildSolidPng`、`wrapAgentWidget`、`setTestSurface`、`tapKey`、`tapVisible`、`enterKey`、`inputText`、`testProvider`、`testChatConfig`、`jsonResponse`、`sseResponse`、`openAiChunk` | Agent UI、协议适配与设置测试 |

## 4. 不可削弱的回归红线

合并、精简或重构测试时，以下防线的断言语义必须完整保留：

- **密钥与网络安全**：拒绝公网明文 HTTP 与云元数据地址；跨源重定向永久剥离认证头；多凭据脱敏；修改供应商 URL 自动解绑旧 Key 且不向新地址发送旧 Key；安全存储失败仅驻留内存不落盘；旧 `includeSettings` 不会静默开启配置备份。
- **计费与数据安全**：`image_propose` 与 `attachment_usage_propose` 待确认态零网络请求；并发双击仅发一次请求；`400` / `unknownBilling` 禁止自动重试；`downloadFailed` 仅支持显式 `retryDownload`；WebDAV 无尾斜杠集合不递归误删分片目录且 GC 受路径白名单保护；并发写入与外部手改冲突保护（`REVISION_CONFLICT` / `ORIGINAL_MODIFIED`）；运行中撤回自动停止助手。
- **引擎、试播与协议不变量**：死循环熔断与逃生恢复；超长合法线性剧本不误报死循环；无纹理不标记 `passed`；拦截虚假完成声明；Anthropic `thinking` 签名回放；上下文压缩不拆散 `assistant(toolCalls) + tool` 组；人物档案回放保持只读且不覆盖观看断点。
- **资源与界面约束**：导出清单的 `dependencies()` 与 `collect()` 保持一致；[`test/app/ak_components_test.dart`](../test/app/ak_components_test.dart) 中针对业务源码的禁用 Material 交互控件扫描保持有效。

## 5. 文档同步与常用命令

重命名、合并或删除测试文件时，同步搜索并更新 `docs/` 下所有引用该测试路径的命令说明，避免按文档执行漏跑测试。

```bash
# 静态分析
flutter analyze

# 运行受影响的测试目录或文件
flutter test test/story_editor/agent/

# 全量测试（默认跳过 *_live_test.dart）
flutter test

# 检查行尾与尾随空白
git diff --check
```

无头 Agent 调试跑道的环境变量与运行方式见 [`test/story_editor/agent_eval/README.md`](../test/story_editor/agent_eval/README.md)。

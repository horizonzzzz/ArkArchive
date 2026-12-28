# 内置 Agent 无头全链路调试跑道

本目录提供一套基于真实 `EditorAgentBridge` 的无头（Headless）批量调试与回归评估工具。日常 `flutter test` 只运行离线单测 [agent_eval_harness_test.dart](agent_eval_harness_test.dart)；真实模型联调入口 [agent_eval_live_test.dart](agent_eval_live_test.dart) 默认跳过，需显式设置 `AGENT_EVAL_ENABLE=1`。

## 配置文件模板（`.temp/agent_eval.json`）

`.temp/` 已被 `.gitignore` 忽略，推荐把本地配置放在 `.temp/agent_eval.json`（环境变量优先级高于文件）：

```json
{
  "chat": {
    "baseUrl": "https://api.example.com/v1",
    "apiKey": "YOUR_CHAT_API_KEY",
    "modelId": "your-vision-model",
    "supportsVision": true,
    "reasoningEffort": "",
    "allowLanHttp": false,
    "contextWindowTokens": 256000
  },
  "image": {
    "mode": "mock",
    "baseUrl": "",
    "apiKey": "",
    "modelId": "",
    "allowLanHttp": false
  },
  "maxModelRequestsPerTurn": 20,
  "maxModelRequestsPerCase": 45,
  "caseTimeoutSeconds": 300,
  "cases": [],
  "outputDir": ".temp/agent_eval",
  "assetCacheDir": ".temp/agent_eval_cache",
  "enableOfficialAssetDownload": true
}
```

> 密钥安全提醒：不要把任何真实 API Key 提交到仓库。跑道落盘的所有 JSON 与 Markdown 报告都会通过 `redactEvalSecrets` 自动把配置的密钥、`Bearer ...` 与常见 `sk-...` 令牌替换为 `***`。

## 环境变量列表

| 环境变量 | 含义 | 默认值 |
| --- | --- | --- |
| `AGENT_EVAL_ENABLE` | 设为 `1` 或 `true` 时启用真实联网评估 | 未设置（跳过） |
| `AGENT_EVAL_CONFIG` | 指定本地 JSON 配置文件路径 | `.temp/agent_eval.json` |
| `AGENT_EVAL_CHAT_BASE_URL` | OpenAI 兼容对话接口根地址 | 空 |
| `AGENT_EVAL_CHAT_API_KEY` | 对话模型 API Key | 空 |
| `AGENT_EVAL_CHAT_MODEL` | 对话模型 ID | 空 |
| `AGENT_EVAL_SUPPORTS_VISION` | 是否启用图片输入（`true`/`false`） | `true` |
| `AGENT_EVAL_REASONING_EFFORT` | 可选思考强度参数，空串表示不传 | 空 |
| `AGENT_EVAL_ALLOW_LAN_HTTP` | 是否允许访问局域网明文 HTTP 对话服务 | `false` |
| `AGENT_EVAL_CONTEXT_WINDOW_TOKENS` | 模型上下文窗口上限 | `256000` |
| `AGENT_EVAL_IMAGE_MODE` | 生图模式：`mock` / `real` / `disabled` | `mock` |
| `AGENT_EVAL_IMAGE_BASE_URL` | `real` 模式下的生图接口根地址 | 空 |
| `AGENT_EVAL_IMAGE_API_KEY` | `real` 模式下的生图 API Key | 空 |
| `AGENT_EVAL_IMAGE_MODEL` | `real` 模式下的生图模型 ID | 空 |
| `AGENT_EVAL_IMAGE_ALLOW_LAN_HTTP` | 是否允许局域网明文 HTTP 生图服务 | `false` |
| `AGENT_EVAL_MAX_REQUESTS_PER_TURN` | 单轮对话最大模型请求数（硬熔断） | `20` |
| `AGENT_EVAL_MAX_REQUESTS_PER_CASE` | 单用例最大模型请求总数（硬熔断） | `45` |
| `AGENT_EVAL_CASE_TIMEOUT_SECONDS` | 单用例超时秒数（`0` 表示不限制超时） | `300` |
| `AGENT_EVAL_CASES` | 逗号分隔的场景 ID 过滤列表，空表示全部 | 全部 5 个场景 |
| `AGENT_EVAL_OUTPUT_DIR` | 报告与产物输出根目录 | `.temp/agent_eval` |
| `AGENT_EVAL_ASSET_CACHE_DIR` | 官方背景/立绘在线缓存目录 | `.temp/agent_eval_cache` |
| `AGENT_EVAL_ENABLE_OFFICIAL_ASSET_DOWNLOAD` | 是否允许 `AssetStore` 联网拉取官方素材纹理 | `true` |

## 常用 PowerShell 命令

运行离线单测（不联网、不消耗 Token）：

```powershell
flutter test test/story_editor/agent_eval/
```

运行全部 5 个真实场景（使用 `.temp/agent_eval.json`）：

```powershell
$env:AGENT_EVAL_ENABLE="1"
flutter test test/story_editor/agent_eval/agent_eval_live_test.dart
```

仅运行单个或指定几个场景（逗号分隔）：

```powershell
$env:AGENT_EVAL_ENABLE="1"
$env:AGENT_EVAL_CASES="image_gen_creation,attachment_upgrade_and_tool_accuracy"
flutter test test/story_editor/agent_eval/agent_eval_live_test.dart
```

使用真实生图服务运行 `image_gen_creation`：

```powershell
$env:AGENT_EVAL_ENABLE="1"
$env:AGENT_EVAL_IMAGE_MODE="real"
$env:AGENT_EVAL_CASES="image_gen_creation"
flutter test test/story_editor/agent_eval/agent_eval_live_test.dart
```

内置场景 ID：

- `text_original_multiturn`：基于文本素材原创剧情 + 3 轮微调
- `comic_original_multiturn`：基于四格漫画分镜图原创剧情 + 2 轮微调
- `adapt_existing_story`：改编已有剧情 + 2 轮微调
- `image_gen_creation`：生图提议 → 确认 → 生成 → 采用 → 写入作品（2 轮）
- `attachment_upgrade_and_tool_accuracy`：附件用途升级确认门控专项

## 输出产物目录结构

```text
.temp/agent_eval/<runId>/
├── summary.md                 # 汇总表与各用例详情（已脱敏）
├── summary.json               # 结构化汇总数据（已脱敏）
└── <caseId>/
    ├── trace.json             # 完整模型请求、消息流、确认事件、异常与指标
    ├── final_story.txt        # 编译后的方舟脚本（失败时记录编译错误）
    ├── project.json           # EditorProject.export() 导出，可直接导入 App 试播
    └── frames/                # 试播帧图片（来自 previewFeedback 与最终试播报告）
```

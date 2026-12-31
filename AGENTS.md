# 项目协作指南

## 项目定位

- 这是一个使用 Flutter 和 Dart 开发的跨平台剧情浏览与播放应用。
- 用户可见品牌名为「方舟档案室」；`ArkArchive` 主要用于 README 和项目介绍。
- `pubspec.yaml` 中的 package name、平台 application ID、CMake binary name、测试 import 等属于内部标识，除非任务明确要求，不要仅因品牌改名而修改。

## 文档维护

- `README.md` 是面向用户的项目首页，结构可参考成熟 Dart/Flutter 开源项目：品牌头部、功能、下载与安装、兼容性、鸣谢和许可证等内容应保持清晰。
- 当功能、支持平台、安装方式或真实 GitHub Release 产物发生变化时，应同步更新 README 的对应用户说明，避免文档与实际下载文件不一致。
- 开发命令、测试记录、CI 排查过程和实现细节通常不放入 README；需要保留的开发背景可写在代码注释、提交说明或其他开发文档中。
- 不要为了让 README 看起来完整而添加未经验证的功能、平台、安装包名称或发布承诺。变更完成后优先根据工作流和实际产物核对下载说明。

## 模块开发参考

修改对应模块前，先阅读相关维护文档；功能或数据契约变化时同步更新，避免再维护平行的设计稿或实现流水账。

- [剧情馆与应用导航](docs/story-library.md)：目录来源、搜索分页、页面状态与播放入口。
- [剧情播放器](docs/story-player.md)：脚本解释、演出时序、音频、断点与人物回放保护。
- [资源映射与离线缓存](docs/asset-cache.md)：资源作用域、完整缓存、任务取消、平台存储和目录迁移。
- [素材导出](docs/story-export.md)：资源清单模型、预览与试听、导出流程、平台边界。
- [设置、应用更新与发行](docs/settings-and-updates.md)：偏好持久化、更新产物选择与发行约定。
- [人物档案](docs/character-archive.md)：人物数据、构建验收、人工维护和台词定位回放。
- [剧情编辑器](docs/story-editor.md)：作品结构、素材与预览、剧情助手、视频导出及验收流程。
- [素材语义索引](docs/editor-material-semantics.md)：音频、图片等素材语义表的数据来源与离线构建流程。
- [剧情编辑器 AI 助手与桌面 MCP](docs/story-editor-agent.md)：内置助手与桌面 MCP 的模块边界、工具与安全契约、离屏试播标准及当前已知限制。
- [测试编写规范](docs/testing.md)：测试文件组织、反冗余约束、公共 helper 复用清单与回归红线。

## 代码与资源

- 业务界面统一使用 `lib/app/theme/components/` 下的 `Ak*` 品牌组件与 `lib/app/theme/tokens/` 下的设计 Token，禁止在业务代码中直接使用 Material 交互控件（如 `FilledButton`、`OutlinedButton`、`TextButton`、`IconButton`、`SwitchListTile`、`CheckboxListTile`、`AlertDialog`、`showModalBottomSheet`、`SnackBar`、`ListTile`、`ExpansionTile`、`TabBar`、`Slider`、`AppBar`）。仅保留剧情舞台选项（`lib/story_player/ui/story_stage.dart` 中的 `FilledButton`）与 `AkDialog` 内部弹层路由封装（`lib/app/theme/components/ak_dialog.dart` 中的 `showModalBottomSheet`）两处豁免。
- 修改用户可见名称时，同时检查 Flutter 根入口、各平台窗口/应用展示名、安装器和桌面入口；内部包名和文件名需确认影响后再改。
- 修改图标时保留源图和生成逻辑的可追溯性。白色背景应从边缘连通区域处理，不能用全局颜色替换破坏主体内部的白色细节。
- 新增脚本或资源时，补充轻量自检；不要为一次性任务引入不必要的依赖或抽象。

## 验证原则

- 新增或修改测试前遵循 [测试编写规范](docs/testing.md)，优先复用既有公共 helper 并保持 `docs/` 中的测试路径同步。
- 文档改动至少检查 Markdown 内容、链接和产物名称是否与 `.github/workflows/` 一致。
- 代码改动优先运行受影响的测试；跨平台构建按当前环境可用的平台验证，并明确记录未验证的平台。
- 失败的检查要区分真实错误与缺少本地 SDK、生成文件或 LSP 配置造成的环境诊断，不要通过删除检查来掩盖问题。

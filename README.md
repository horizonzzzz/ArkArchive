<div align="center">

<img src="assets/branding/arkarchive.png" alt="方舟档案室图标" width="192" height="192" />

# 方舟档案室

**ArkArchive**

一款用于浏览、阅读、播放与创作《明日方舟》剧情的非官方同人应用。

![Flutter](https://img.shields.io/badge/Flutter-02569B?logo=flutter&logoColor=white)
![Dart](https://img.shields.io/badge/Dart-0175C2?logo=dart&logoColor=white)
![平台](https://img.shields.io/badge/平台-Android%20%7C%20Windows%20%7C%20macOS%20%7C%20Linux-555555)
![许可证](https://img.shields.io/github/license/horizonzzzz/ArkArchive)
![Release](https://img.shields.io/github/v/release/horizonzzzz/ArkArchive)

简体中文 · [English](README.en.md) · [下载应用](https://github.com/horizonzzzz/ArkArchive/releases) · [反馈问题](https://github.com/horizonzzzz/ArkArchive/issues)

</div>

## 应用截图

以下为 Windows 客户端与 Android 移动端的界面预览，应用支持暗色与明亮色双主题，预览统一使用默认暗色主题。

### Windows 客户端

<p align="center">
  <img src="docs/screenshots/desktop-library.png" width="49%" alt="Windows 桌面端剧情馆" />
  <img src="docs/screenshots/desktop-player.png" width="49%" alt="Windows 桌面端剧情播放" />
</p>

<p align="center">
  <sub>剧情馆 · 剧情播放</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-characters.png" width="49%" alt="Windows 桌面端人物档案详情" />
  <img src="docs/screenshots/desktop-export.png" width="49%" alt="Windows 桌面端素材导出预览" />
</p>

<p align="center">
  <sub>人物档案 · 素材导出预览</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-editor.png" width="49%" alt="Windows 桌面端剧情创作编辑器" />
  <img src="docs/screenshots/desktop-editor-agent.png" width="49%" alt="Windows 桌面端 AI 剧情助手实时协作" />
</p>

<p align="center">
  <sub>剧情创作编辑器 · AI 剧情助手实时协作</sub>
</p>

<p align="center">
  <img src="docs/screenshots/desktop-ai-settings.png" width="49%" alt="Windows 桌面端 AI 剧情助手多供应商配置" />
  <img src="docs/screenshots/desktop-settings.png" width="49%" alt="Windows 桌面端基础设置" />
</p>

<p align="center">
  <sub>AI 剧情助手多供应商配置 · 基础设置</sub>
</p>

### Android 移动端

<p align="center">
  <img src="docs/screenshots/mobile-library.png" width="24%" alt="Android 移动端剧情馆" />
  <img src="docs/screenshots/mobile-characters.png" width="24%" alt="Android 移动端人物档案" />
  <img src="docs/screenshots/mobile-editor.png" width="24%" alt="Android 移动端剧情创作" />
  <img src="docs/screenshots/mobile-editor-agent.png" width="24%" alt="Android 移动端 AI 剧情助手" />
</p>

<p align="center">
  <sub>剧情馆 · 人物档案 · 剧情创作 · AI 剧情助手</sub>
</p>

<p align="center">
  <img src="docs/screenshots/mobile-player.png" width="100%" alt="Android 移动端横屏剧情播放" />
</p>

<p align="center">
  <sub>横屏剧情播放</sub>
</p>

## 功能特性

- **剧情分类与离线全文检索**：收录主线章节、活动、故事集、插曲、别传与玩法剧情，提供统一搜索中枢，可在「剧情目录」与「台词全文」间即时切换；内置随应用打包的离线全文索引，支持多词组合、引号短语、`-词` 排除以及分类、文本类型与说话人筛选，支持上下文抽屉浏览相邻对白并从任意命中句进入回放（不改写原观看进度）。桌面端支持 `Ctrl+K` 快捷搜索与右键菜单，移动端支持滑动切页与长按菜单。
- **人物档案**：按姓名、代号或英文名检索干员与剧情角色，查看不同形态资料、立绘与已识别出场记录；支持职业、阵营、星级筛选与「全部台词」直达全文检索，深层资料与台词默认折叠。可从台词节选进入回放且不覆盖原有观看断点。人物文本随应用提供可离线阅读，图片按需联网缓存。
- **高还原播放器与剧本阅读模式**：还原原作视觉排版与剧场级演出，支持立绘与表情差分切换、背景与运镜变换、火焰/烟雾/雨雪/风沙/刀光/速度线/电视噪声等粒子与动态遮罩特效、剧情内嵌视频（Android、Windows、macOS 原生播放，Linux 自动跳过继续推进）；支持自定义博士称呼、打字机逐字输出、自由旁白贴纸、倒计时和分支剧情选择；完整播放 BGM（含前奏与无缝循环）、环境音与角色音效并支持分轨调音，提供自动播放、历史对白回顾、断点自动记忆与进度条缩略预览跳转（含回退与长按 2/4/8/16 倍速快进）。支持无损双向切换**剧本式纯文本阅读模式**，以说话人头像、可折叠选项分支与内联 CG 缩略图纵向阅读，并可在设置中指定默认打开模式。
- **离线缓存**：剧本、图片、音频与内嵌视频按需异步加载；支持逐条缓存或在章节卡片与详情页一键「缓存整章」（自动跳过已缓存项并支持批量暂停/取消）；提供移动网络下载提醒、并发下载控制、桌面端自定义缓存目录，以及按剧情查看占用空间与清理缓存。
- **个人收藏、台词摘录本与远程备份**：支持收藏章节与人物，以及在播放器、对话记录或全文检索中收藏单句或段落台词并添加批注与标签；支持在播放器内离屏生成无界面干扰的 16:9 高还原舞台截图与多句电影字幕拼接长图，或在摘录本生成方舟风格档案摘录卡片（桌面端保存 PNG，Android 端通过系统分享面板保存或发送）。支持通过 WebDAV 与 S3 兼容对象存储进行增量备份与跨设备恢复，可按「剧情相关」（观看断点、已读记录、收藏与摘录）、「创作」（本地草稿与随稿素材，不含 AI 对话历史）与「配置」（应用偏好及可选的 AI 对话与生图配置，默认不勾选，仅建议在受信任的私密 HTTPS 服务启用）三项按需组合。
- **素材导出**：在剧情条目菜单中将涉及的背景、CG、立绘（含表情差分）、BGM、音效与原始脚本以可读文件名导出（桌面端输出本地目录，Android 端打包为 ZIP 并通过系统分享面板保存或发送）；导出前可按项勾选并预览缩略图、大图与 30 秒试听，已缓存剧情离线即可导出，并生成 `manifest` 校验清单。导出素材仅供个人收藏与学习，版权归属鹰角网络。
- **剧情创作编辑器与视频导出**：在独立本地草稿中按「作品 → 幕 → 分镜 → 命令」编排对白、背景/CG（含缩放与运镜）、人物立绘与切入、舞台文字、镜头滤镜/震动/景深、方向幕布、分支跳转、BGM/音效混音及已接入的剧情特效；桌面宽屏提供**演出台**、**编排台**（多轨可视化时间轴与舞台监视器）与**剧本台**（对白表格与查找替换）三工作区。支持从官方剧情一键派生、按人物或篇章离线语义检索官方素材、上传本地图片与音频、直接拖动舞台对象并全屏试播；支持撤销/重做、自动保存、30 天软删除回收站、作品包导入/导出与脚本/对白表/字幕导出，每部作品素材配额默认为 1 GiB 并可在设置中调整。支持**视频导出**：桌面端通过 FFmpeg 导出 MP4 / WebM（内置 B 站、小红书等平台预设、多预设批量后台导出，并支持应用内一键下载安装托管 FFmpeg 组件），Android 端通过系统原生硬件编码导出 MP4 并直存相册或系统分享。[使用说明](docs/story-editor.md)。
- **内置 AI 剧情助手（Agent）**：集成于剧情编辑器内，默认关闭且可独立启用，手动编辑、试播与打开已保存作品不依赖任何模型服务。
  - **多协议与多供应商配置**：支持 OpenAI Chat Completions、OpenAI Responses、Anthropic Messages 与 Google Gemini 四种协议，内置常见主流云端及本地 Ollama 预设；支持维护多套供应商档案并一键热切换、按模型独立配置视觉识图、思考开关、思考强度与上下文上限，提供连接与能力探测，API Key 通过系统安全存储按供应商隔离保存。
  - **实时直改与离屏试播校验**：支持多选剧本（TXT/MD）、图片与音频附件；助手可读取作品结构与指令目录、检索官方全类型素材与语义标签、基于版本校验的事务批量增改幕/分镜/指令并实时同步至舞台与结构树；每次写入自动接入编辑器统一撤销栈，提供单步撤销、「撤回本轮」与首次写入前自动快照；写入后自动执行静态校验与真实纹理离屏试播，检查语法、分支可达性、字幕遮挡与立绘焦点；按作品独立留存多条历史对话，支持搜索与恢复续聊（对话历史与普通附件不计入作品素材配额）。
  - **可选生图服务与二次确认**：支持独立配置文生图与参考图编辑接口，并内置面向立绘的边缘连通纯色去底工具（保护角色主体内部白色细节）；所有生图请求、生成图采用以及附件写入作品均须在应用内经用户二次确认（接受 / 拒绝）。界面按可用宽度自适应为多栏并排、互斥停靠、侧滑抽屉或移动端全屏对话视图。

应用原生支持 Android、Windows、macOS 与 Linux；设置页可查看版本与开源信息并检查 GitHub 最新发布。更新包在应用内下载，显示进度、速度与剩余时间；GitHub 下载具备完整性校验信息时自动尝试公开加速代理并支持换源，缺少校验信息时直连 GitHub，检测接口受限时改用备用通道。Android 下载完成后可直接安装（首次需「未知来源」授权），Windows 可直接运行安装程序。

## 后续开发计划

- **完善暂时未支持和支持不到位的演出特性**
- **剧情编辑器进阶编排能力**：继续补齐关键帧曲线、分支可视化与分层版本历史等进阶创作功能。
- **更多 PRTS 档案资源**：支持查看 PRTS 上的其他档案类资源，扩展剧情之外的资料浏览。

## 下载与安装

前往 [GitHub Releases](https://github.com/horizonzzzz/ArkArchive/releases) 下载适合您设备的最新安装包（文件名已包含对应版本号）：

- **Android**：提供通用版（Universal）及主流架构（ARM64、ARM32、x86_64）的 APK 安装包。
- **Windows (x64)**：提供快速安装包（Setup）与免安装便携包（Zip）。
- **macOS (Universal)**：提供通用 DMG 镜像安装包（支持 Apple Silicon 与 Intel 芯片），打开后将应用拖入「应用程序」文件夹即可。
- **Linux (x64 / ARM64)**：提供 DEB 安装包、开箱即用的 AppImage 以及独立 tar.gz 压缩包。

## 版本与兼容性

Android Release 从签名变更后的版本起使用固定密钥签名，可以直接覆盖安装；从更早的版本升级到该版本仍需卸载一次，本地缓存和观看断点会随之丢失。Windows 与 macOS 安装包未配置代码签名，系统可能显示安全提示；macOS 首次打开如被 Gatekeeper 拦截，将应用拖入「应用程序」后可在终端执行 `xattr -cr /Applications/arknights_story_player.app` 放行。正式安装前请备份本地数据，并从本项目的 GitHub Releases 下载文件。

## 鸣谢与声明

- [PRTS](https://prts.wiki/)：提供剧情索引及相关数据资源；本项目的剧情播放器演出与交互逻辑参考了 PRTS 的播放器实现，特此致谢。
- [鹰角网络](https://www.hypergryph.com/)：创作《明日方舟》及其游戏内容。
- [Linux.do](https://linux.do/)：感谢 LINUX DO 社区提供开放、友善的技术交流平台。

本项目为非官方同人项目，与鹰角网络无从属或合作关系。《明日方舟》及其剧情、角色、图像、音乐等游戏资源的版权归鹰角网络所有。

## 许可证

本项目代码采用 [MIT License](LICENSE) 开源。游戏资源及其他第三方资源不属于该许可范围，其权利与使用条款由各自权利人决定。

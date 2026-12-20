# 本地游戏资源与解包工作区

存放明日方舟 PC 端原始游戏资源（AssetBundle）与 ArkUnpacker 解包器，供本地素材提取和调试使用。资源体积约 31 GB，整个目录不入库（见根目录 `.gitignore`），仅本说明文件入库。

## 目录结构

```text
tool/game_assets/
├─ README.md                 本说明
├─ ArkUnpacker-v5.3.1.exe    ArkUnpacker v5.3.1（isHarryh/Ark-Unpacker）
└─ ab/                       合并后的游戏 .ab 资源
```

`ab/` 按 ArkUnpacker 文档的做法由两部分合并，热更新资源覆盖同名文件：

1. 初始资源：`Arknights_Data\StreamingAssets\AB\Windows`（约 25 GB）
2. 热更新资源：`Arknights_Data\PersistentData\Bundles`（约 5.8 GB）

本机游戏安装目录：`D:\Program Files\Hypergryph Launcher\games\Arknights Game`。

## 游戏版本更新后刷新资源

在仓库根目录执行（robocopy 退出码小于 8 即为成功）：

```bat
robocopy "D:\Program Files\Hypergryph Launcher\games\Arknights Game\Arknights_Data\StreamingAssets\AB\Windows" "tool\game_assets\ab" /E /R:1 /W:1
robocopy "D:\Program Files\Hypergryph Launcher\games\Arknights Game\Arknights_Data\PersistentData\Bundles" "tool\game_assets\ab" /E /IS /IT /R:1 /W:1
```

第二条的 `/IS /IT` 保证同名文件一律以热更新版本覆盖。

## 使用解包器

- 交互模式：直接运行 `ArkUnpacker-v5.3.1.exe`，「一键执行」会解包程序所在目录的子文件夹。
- 命令行模式（解包 `ab/`，按源 AB 文件分组导出到 `Unpacked/`）：

```bat
ArkUnpacker-v5.3.1.exe -m ab -i ab -o Unpacked -g
```

解包输出目录（如 `Unpacked/`、`Combined/`）位于本目录下，同样被 gitignore 覆盖，不要提交。

参考文档：<https://github.com/isHarryh/Ark-Unpacker>

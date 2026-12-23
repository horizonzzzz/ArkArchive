#ifndef AppVersion
  #error AppVersion is required
#endif

#ifndef OutputBaseFilename
  #define OutputBaseFilename "arknights_story_player-v" + AppVersion + "-windows-x64-setup"
#endif

[Setup]
AppId=arknights_story_player
AppName=方舟档案室
AppVersion={#AppVersion}
DefaultDirName={localappdata}\Programs\ArknightsStoryPlayer
DefaultGroupName=方舟档案室
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\..\dist
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\arknights_story_player.exe
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Files]
; Release 目录递归收集，包含应用可执行文件、随包 MCP 服务 arkarchive-mcp.exe 及运行数据；
; Inno Setup 卸载时会自动移除 {app} 下这些由本条目安装的文件。
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\方舟档案室"; Filename: "{app}\arknights_story_player.exe"

[Run]
Filename: "{app}\arknights_story_player.exe"; Description: "启动方舟档案室"; Flags: nowait postinstall skipifsilent

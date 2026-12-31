; GitApps Windows 安装程序（Inno Setup 6.5+）
; 构建：ISCC.exe /DAppVersion=0.2.0 installer\gitapps.iss
; 前置：先 flutter build windows --release，产物在 build\windows\x64\runner\Release
; 不签名（用户定版）：首次运行 SmartScreen 点「仍要运行」。

#ifndef AppVersion
  #define AppVersion "0.2.0"
#endif
#ifndef SourceDir
  #define SourceDir "..\build\windows\x64\runner\Release"
#endif

#define AppName "GitApps"
#define AppPublisher "lhjyxy"
#define AppExeName "gitapps.exe"
#define AppURL "https://github.com/lhjyxy/GitApps"

[Setup]
; AppId 固定不变：覆盖升级靠它认同一软件，改了会变成两个软件并存
AppId={{5E9FAC98-9122-4671-BB0D-919520DF689C}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes
LicenseFile=..\LICENSE
OutputDir=..\dist
OutputBaseFilename=GitApps-Setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
; 装到 Program Files 需要管理员；协议写 HKLM 同理
PrivilegesRequired=admin
; x64compatible（Inno 6.3+）：x64 Windows 原生 + ARM64 Windows 11 x64 仿真都放行；
; 写 x64 只认真 x64，ARM64 模拟机报「不支持当前 Windows 版本」（用户实证）
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
; 覆盖升级：同 AppId 自动装回原目录；运行中先关（单实例互斥名与 main.cpp 一致）
AppMutex=GitAppsSingleInstance
CloseApplications=yes
RestartApplications=no
; 不签名：不设 SignTool

[Languages]
; Inno Setup 6 官方不带简体中文，语言文件随仓 vendored（MIT，见 ChineseSimplified-LICENSE.txt）
Name: "chinesesimplified"; MessagesFile: "ChineseSimplified.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: checkedonce

[Files]
; Release 整目录：exe + flutter_windows.dll + data\ 必须同目录，缺一启动不了；
; CI 已把 VC++ 运行库 MSVCP140/VCRUNTIME140/VCRUNTIME140_1 拷入 Release
; app-local 随包（干净系统缺运行库实证无法启动），此处递归一并装入
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\{#AppName}"; Filename: "{app}\{#AppExeName}"; WorkingDir: "{app}"
Name: "{group}\卸载 {#AppName}"; Filename: "{uninstallexe}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; WorkingDir: "{app}"; Tasks: desktopicon

[Registry]
; gitapps:// 协议（HKLM 全机；应用启动时另写 HKCU 覆盖为当前路径，卸载删 HKLM 这一份）
Root: HKLM; Subkey: "Software\Classes\gitapps"; ValueType: string; ValueName: ""; ValueData: "URL:GitApps Protocol"; Flags: uninsdeletekey
Root: HKLM; Subkey: "Software\Classes\gitapps"; ValueType: string; ValueName: "URL Protocol"; ValueData: ""
Root: HKLM; Subkey: "Software\Classes\gitapps\DefaultIcon"; ValueType: string; ValueName: ""; ValueData: "{app}\{#AppExeName},0"
Root: HKLM; Subkey: "Software\Classes\gitapps\shell\open\command"; ValueType: string; ValueName: ""; ValueData: """{app}\{#AppExeName}"" ""%1"""

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent

; 覆盖升级与卸载都保留用户数据：%APPDATA%\GitApps（supportDir）与
; %USERPROFILE%\Downloads\GitApps（下载目录）不在 {app} 内，
; 本脚本不写 [UninstallDelete] 去删它们，升级只换程序文件。

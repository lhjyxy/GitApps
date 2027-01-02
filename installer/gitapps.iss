; GitApps Windows 安装程序（Inno Setup 6.5+）
; 构建：ISCC.exe /DAppVersion=0.5.0 installer\gitapps.iss
; 前置：先 flutter build windows --release，产物在 build\windows\x64\runner\Release
; 不签名（用户定版）：首次运行 SmartScreen 点「仍要运行」。

#ifndef AppVersion
  #define AppVersion "0.5.0"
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
; 条款随安装语言切换：见 [Languages] 各行 LicenseFile（中文向导中文条款、英文向导英文 GPL 原文）
OutputDir=..\dist
OutputBaseFilename=GitApps-Setup-{#AppVersion}
SetupIconFile=..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
Compression=lzma2/ultra64
SolidCompression=yes
WizardStyle=modern
ShowLanguageDialog=yes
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
; 与软件内 24 种界面语言一致（lib/engine/l10n.dart）；官方 isl 随 Inno 6.5+ 编译器，
; 非官方 7 种 vendored 于 lang\（jrsoftware/issrc Unofficial，印地/孟加拉为旧版译文）；
; 条款逐语言 LicenseFile，译文仅供参考、GPL-3.0 英文原文具法律效力
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"; LicenseFile: "License.zh-CN.txt"
Name: "chinesetraditional"; MessagesFile: "compiler:Languages\ChineseTraditional.isl"; LicenseFile: "licenses\License.zh-TW.txt"
Name: "english"; MessagesFile: "compiler:Default.isl"; LicenseFile: "..\LICENSE"
Name: "japanese"; MessagesFile: "compiler:Languages\Japanese.isl"; LicenseFile: "licenses\License.ja.txt"
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"; LicenseFile: "licenses\License.ko.txt"
Name: "german"; MessagesFile: "compiler:Languages\German.isl"; LicenseFile: "licenses\License.de.txt"
Name: "french"; MessagesFile: "compiler:Languages\French.isl"; LicenseFile: "licenses\License.fr.txt"
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"; LicenseFile: "licenses\License.es.txt"
Name: "portuguese"; MessagesFile: "compiler:Languages\BrazilianPortuguese.isl"; LicenseFile: "licenses\License.pt.txt"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"; LicenseFile: "licenses\License.ru.txt"
Name: "arabic"; MessagesFile: "compiler:Languages\Arabic.isl"; LicenseFile: "licenses\License.ar.txt"
Name: "hindi"; MessagesFile: "lang\Hindi.isl"; LicenseFile: "licenses\License.hi.txt"
Name: "indonesian"; MessagesFile: "lang\Indonesian.isl"; LicenseFile: "licenses\License.id.txt"
Name: "vietnamese"; MessagesFile: "lang\Vietnamese.isl"; LicenseFile: "licenses\License.vi.txt"
Name: "thai"; MessagesFile: "compiler:Languages\Thai.isl"; LicenseFile: "licenses\License.th.txt"
Name: "italian"; MessagesFile: "compiler:Languages\Italian.isl"; LicenseFile: "licenses\License.it.txt"
Name: "dutch"; MessagesFile: "compiler:Languages\Dutch.isl"; LicenseFile: "licenses\License.nl.txt"
Name: "polish"; MessagesFile: "compiler:Languages\Polish.isl"; LicenseFile: "licenses\License.pl.txt"
Name: "turkish"; MessagesFile: "compiler:Languages\Turkish.isl"; LicenseFile: "licenses\License.tr.txt"
Name: "ukrainian"; MessagesFile: "compiler:Languages\Ukrainian.isl"; LicenseFile: "licenses\License.uk.txt"
Name: "farsi"; MessagesFile: "lang\Farsi.isl"; LicenseFile: "licenses\License.fa.txt"
Name: "urdu"; MessagesFile: "lang\Urdu.isl"; LicenseFile: "licenses\License.ur.txt"
Name: "bengali"; MessagesFile: "lang\Bengali.isl"; LicenseFile: "licenses\License.bn.txt"
Name: "malaysian"; MessagesFile: "lang\Malaysian.isl"; LicenseFile: "licenses\License.ms.txt"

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

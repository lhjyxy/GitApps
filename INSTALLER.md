# GitApps Windows exe 安装程序

用户反馈：zip 解压出一堆散文件（exe/dll/data 必须同目录，单独拿 exe 缺
flutter_windows.dll 起不来）。解法两条并行：①zip 内加 `GitApps\` 文件夹层；
②Inno Setup 单文件安装程序 `GitApps-Setup-<版本>.exe`，双击装完桌面有图标。

## 现成方案对比（组装厂选型）

| 方案 | 产物 | 许可 | CI 适配 | 判定 |
|---|---|---|---|---|
| **Inno Setup** | setup.exe | 开源（改 BSD），商用请购授权，本项目开源免费 | windows-latest 预装 iscc（多源实证），缺失时 choco 兜底 | **采用**：脚本即文件/图标/注册表清单，中文向导、卸载项、协议注册现成 |
| NSIS | setup.exe | zlib，完全免费 | 需另装；可 Linux 交叉编译 makensis | 备选：脚本语言老、每步手写，中文向导不如 Inno 现成 |
| WiX | MSI | MS-RL；v6 起官方二进制带维护费（OSMF，营收门槛豁免） | runner 预装旧版 WiX v3 | 不用：企业 MSI 场景才需要，XML 维护重，与「不付费」口径有摩擦 |
| Velopack | setup.exe+增量更新 | MIT | 需应用内集成更新框架+自托管更新源 | 后置：自更新是另一批事，本批只要安装程序；将来做自更新再评估 |

证据：Inno/NSIS/WiX/Velopack 许可与定位对比
<https://omnihorn.com/blog/windows-installer-software-compared>、
<https://licenseseat.com/msi-vs-exe>；runner 预装 Inno Setup
<https://licenseseat.com/inno-setup-script-examples>（iscc 在 PATH）、
反例称需 choco 安装
<https://github.com/kerryhatcher/rustywx/blob/HEAD/docs/research/windows-packaging.md>，
故 workflow 写「先找 iscc，找不到 choco install innosetup」双路兜底，不赌预装。

## 安装脚本 installer/gitapps.iss

- 装到 `{autopf}\GitApps`（Program Files），管理员权限，Win10+（Flutter 下限）。
  架构 `ArchitecturesAllowed=x64compatible` +
  `ArchitecturesInstallIn64BitMode=x64compatible`（Inno 6.3+ 标识，官方
  whatsnew 实证 <https://jrsoftware.org/files/is6.3-whatsnew.htm>）：x64
  Windows 原生运行，ARM64 Windows 11 靠系统 x64 仿真运行；此前写 `x64`
  只认真 x64，ARM64 模拟机装 Setup 报「此程序不支持当前计算机运行的
  Windows 版本」（用户截图实证）。ARM64 Windows 10 不支持 x64 仿真，
  Inno 官方亦不支持。文件夹版同理：包内是 x64 二进制，ARM64 Win11
  解压后双击 gitapps.exe 由系统仿真运行，无需改包。
- 桌面快捷方式（任务默认勾选）+ 开始菜单组（含卸载项），卸载走系统「应用」列表。
- `gitapps://` 协议写 HKLM `Software\Classes\gitapps`，卸载删除；应用启动时
  另写 HKCU 覆盖为当前 exe 路径（platform_bridge.cpp RegisterProtocol），两处不冲突。
- 中文界面：Inno Setup 6 官方不带简体中文（7 才自带），语言文件随仓 vendored
  `installer/ChineseSimplified.isl`（kira-96 维护，MIT，许可同目录
  `ChineseSimplified-LICENSE.txt`，支持 Inno 6.5+）；英文为第二语言。
- 覆盖升级保数据：AppId 固定 GUID
  `{5E9FAC98-9122-4671-BB0D-919520DF689C}`，同 AppId 自动装回原目录只换程序文件；
  用户数据在 `%APPDATA%\GitApps` 与 `Downloads\GitApps`，不在安装目录，
  升级与卸载都不删。运行中升级靠 AppMutex（与 main.cpp 单实例互斥名一致）提示关闭。
- 不签名（用户定版）：不设 SignTool；SmartScreen 首次拦截点「仍要运行」，
  发布说明须写明。
- 版本号构建时传入：`ISCC.exe /DAppVersion=0.2.0 installer\gitapps.iss`，
  产物 `dist\GitApps-Setup-0.2.0.exe`。本地手编前先 `flutter build windows --release`。

## VC++ 运行库

`gitapps.exe`/`flutter_windows.dll` 导入 MSVCP140.dll、VCRUNTIME140.dll、
VCRUNTIME140_1.dll（本机 strings 全导入表实查 0.2.0 产物，非系统 dll 只有
这三个；api-ms-win-* 是 Win10+ 系统 UCRT，不用带）。用户模拟机截图已实证：
干净系统缺 MSVCP140.dll 直接无法启动。解法 app-local：workflow 优先从 runner
的 VS redist 目录（`VC\Redist\MSVC\<版本>\x64\Microsoft.VC143.CRT`，微软
官方随应用分发位置）拷这三个 dll 进 Release，找不到再退 System32 同名文件；
拷入发生在打 zip 与编安装程序之前，文件夹版 zip 与 Setup.exe 同时带，
不另下 25MB 的 vc_redist、安装器也不用检测静默装运行库。

## workflow 追加（接口无 workflows 权限，须浏览器网页编辑）

文件 `.github/workflows/build-windows.yml`（分支 windows-flutter-ci）改两处：

1. `on.push.paths` 数组加 `'installer/**'`。
2. 把现有 `Package zip + sha256` 步骤与 `upload-artifact` 步骤整段替换为：

```yaml
      - name: Stage release (folder layer + VC runtime dlls)
        shell: pwsh
        run: |
          $rel = 'build/windows/x64/runner/Release'
          # VC++ 运行库 app-local：干净系统缺 MSVCP140.dll 起不来（用户模拟机实证）
          $crt = Get-ChildItem "${env:ProgramFiles}\Microsoft Visual Studio\2022\*\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
          foreach ($dll in 'MSVCP140.dll','VCRUNTIME140.dll','VCRUNTIME140_1.dll') {
            $src = if ($crt -and (Test-Path "$crt\$dll")) { "$crt\$dll" } else { "$env:SystemRoot\System32\$dll" }
            Copy-Item $src $rel
            Write-Host "runtime $dll <- $src"
          }
          New-Item -ItemType Directory -Force stage/GitApps | Out-Null
          Copy-Item "$rel/*" stage/GitApps -Recurse
          Compress-Archive -Path stage/GitApps -DestinationPath GitApps-Flutter-Windows.zip
          (Get-FileHash GitApps-Flutter-Windows.zip -Algorithm SHA256).Hash | Out-File GitApps-Flutter-Windows.zip.sha256
          Get-Content GitApps-Flutter-Windows.zip.sha256
      - name: Build Inno Setup installer
        shell: pwsh
        run: |
          $iscc = (Get-Command iscc -ErrorAction SilentlyContinue).Source
          if (-not $iscc) {
            $iscc = Get-ChildItem 'C:\Program Files (x86)','C:\Program Files' -Filter ISCC.exe -Recurse -Depth 3 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName
          }
          if (-not $iscc) {
            choco install innosetup --no-progress -y
            $iscc = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
          }
          & $iscc /DAppVersion=0.2.0 installer\gitapps.iss
          if ($LASTEXITCODE -ne 0) { throw "ISCC failed: $LASTEXITCODE" }
          (Get-FileHash dist/GitApps-Setup-0.2.0.exe -Algorithm SHA256).Hash | Out-File dist/GitApps-Setup-0.2.0.exe.sha256
          Get-ChildItem dist
      - uses: actions/upload-artifact@v4
        with:
          name: GitApps-Flutter-Windows
          path: |
            GitApps-Flutter-Windows.zip
            GitApps-Flutter-Windows.zip.sha256
            dist/GitApps-Setup-0.2.0.exe
            dist/GitApps-Setup-0.2.0.exe.sha256
          retention-days: 14
```

版本号 0.2.0 在 workflow 里出现 4 处，发新版时与 iss 默认值一起改。
zip 解压后为单个 `GitApps\` 文件夹，exe/dll/data 在里面同目录。

## 验证状态

- 本机 Linux 无 Inno Setup，iss 未实编；语法按 Inno 6 文档与现成脚本核对，
  首编在 CI，报错读日志修。
- 已推普通文件到 windows-flutter-ci：installer/gitapps.iss、
  installer/ChineseSimplified.isl、installer/ChineseSimplified-LICENSE.txt、
  INSTALLER.md（installer/** 未进 workflow paths 前不触发构建，属预期）。
- 待浏览器改 workflow 后 CI 出包，模拟机复验：双击 Setup 中文向导→装完桌面
  图标启动→覆盖重装保数据→系统应用列表卸载→gitapps:// 拉起。

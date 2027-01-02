# 推 CI 出 Setup（父代理浏览器通道）
本机无 .git、gh 未登录，子代理无法推送。父代理走既有通道推 windows-flutter-ci：
1. 同步 rewrite/ 全目录（含 windows/runner、lib、test、pubspec）。
2. workflow build-windows.yml 改：working-directory rewrite、paths 加 rewrite/**、analyze+test、build windows release、Inno Setup 用 installer/gitapps.iss（AppVersion 对齐 0.2.0）出 GitApps-Setup-0.2.0.exe，只交付 Setup。
3. 未发布未签名，不碰 main。

# 平台批逐文件审阅（旧 windows/ → rewrite/windows/）
- CMakeLists.txt/runner/CMakeLists.txt：二进制名 gitapps、运行库随包逻辑保留；generated_plugin_registrant 改空注册（rewrite 无插件依赖，WebView2 走降级，防旧 webview 插件残留链接失败）。
- runner/main.cpp：单实例互斥+WM_COPYDATA 转发保留。
- runner/platform_bridge.cpp（1415行）：托盘/JumpList/协议注册/任务栏进度/拖放/注册表三处+快捷方式枚举/DPAPI CryptProtectData/安装卸载/标题栏主题保留；安卓残留方法（root/shizuku/vibrate 等）原生侧回空/拒绝，Dart 侧不暴露入口。
- runner/win32_window.cpp：窗口记忆（GetWindowPlacement 落盘恢复）、Snap 系统贴靠保留。
- runner/flutter_window/utils/Runner.rc/manifest：图标黑猫同源 ico、DPI 清单保留。
- Dart platform_bridge.dart：只暴露 Windows 方法，失败降级不崩。
- WebView2：无插件时 webViewVersion 回空→UI 人话降级+系统浏览器按钮，不裸露 0x8007041D 原始异常。
- 镜像：151 条逐条探活（2027-01-02 本机 raw README），66 活默认开、85 默认关观察；本机非大陆网络，结果不代表大陆可用性。

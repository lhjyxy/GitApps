# 复用逐函数审阅台账（未审不得进新工程）

判据：是否适合 Windows 桌面；不适合改写或删，不照搬安卓假设。

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| desktop_logic.dart:DesktopNavHistory（新写） | 桌面 Alt+←/→ 历史，无安卓残留 | 新写 | windows_rewrite_batch_test 导航历史 |
| desktop_logic.dart:DesktopSelection（新写） | Ctrl/Shift 多选桌面口径 | 新写 | 多选测试 |
| desktop_logic.dart:windowsAppIdentityKey（新写） | 去版本/架构尾巴归一，Windows 名称口径 | 新写 | 合并去重测试 |
| desktop_logic.dart:isWindowsInstalledSource（新写） | 只认 windows- 来源，安卓包名不算已装 | 新写 | 合并测试 |
| desktop_logic.dart:mergeWindowsInstalled（新写） | 原生优先、便携补漏 | 新写 | 合并测试 |
| models.dart:InstalledApp | 含安卓签名/manifest 字段不适合 | 删签名/系统应用字段，只留 Windows 身份→installed_app.dart | 合并测试 |
| update_logic.dart:*（整文件） | 未逐函数审完 | 未进新工程（已撤出），下批逐函数审后迁 | — |
| models.dart/l10n.dart 其余 | 未审 | 未进新工程（已撤出） | — |
| 搜索/下载/镜像/翻译/推荐/登录 engine | 未审 | 待逐函数登记后迁入 | — |

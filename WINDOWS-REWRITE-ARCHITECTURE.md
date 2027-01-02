# Windows 干净重做架构 + 功能矩阵（2027-01-02 用户定版）

旧工程 `GitApps-Flutter-Windows/` 保留可回退不删；新工程 `rewrite/`，
参考旧代码引擎/逻辑/数据，UI+操作逻辑+平台层按 Windows 桌面重写，
安卓残留零。每批 analyze+测试+CI 出 Setup（只交付安装程序）。

## 分层
- `rewrite/lib/app/` 外壳：固定左栏、命令栏、状态栏、导航历史（Alt+←/→/鼠标侧键）、多窗口/分栏（后批）
- `rewrite/lib/ui/` 内容页：发现/搜索/详情/应用库/收藏/刷项目/设置/关于，鼠标键盘优先、双击打开、右键菜单、拖拽、多选批量、列表键盘导航、搜索聚焦
- `rewrite/lib/platform/` Win32：注册表三处+开始菜单/桌面快捷方式+MSIX、JumpList、托盘、gitapps:// 协议、拖放、单实例、任务栏进度、WebView2（捕获不支持降级软件渲染→人话+系统浏览器）、UAC 安装 exe/msi/msix/zip 便携
- `rewrite/lib/engine/` 纯逻辑复用参考：搜索/下载多线程镜像/翻译/推荐/登录刷新/更新判定；自更新只认 Windows 包 Setup>msi/msix>exe>windows zip，绝不 apk，无包明示
- 删除：底部标签、左滑主路径、长按主路径、Root/Shizuku、振动、APK 提取、安卓包名识别作已装判定

## 功能矩阵台账（逐项保证，缺项不称完成）
| 功能 | 来源 | 状态 |
|---|---|---|
| 发现/搜索（母语扩展/纠错/双路融合） | engine 复用 | 待接 UI |
| 详情/相关推荐/刷项目 | engine 复用 | 待接 UI |
| 下载多线程/镜像/竞速/并行 | engine 复用 | 待接 UI |
| 安装 exe/msi/msix/zip/UAC/架构自动 | platform 重写 | 逻辑已入旧批，待迁 |
| 应用库注册表/快捷方式/便携/更新只认 Win 包 | platform 重写 | 逻辑已入旧批，待迁 |
| 自更新只认 Windows 包 | engine | 已修+测试（旧批） |
| 登录/凭据刷新/多账号 | engine 复用 | 待接 UI |
| 翻译多引擎+AI 自定义 | engine 复用 | 待接 UI |
| 推荐/收藏/点赞/星标 | engine 复用 | 待接 UI |
| 内置浏览器 WebView2 降级 | platform 重写 | 已修旧批，待迁 |
| JumpList/托盘/协议/拖拽/快捷键/右键/多选 | platform+app | 部分已入，待迁 |
| 24 语言+安装程序条款随语言 | 复用 | 待迁 |
| 黑猫图标全表面 | 复用 | 已正常（用户确认） |
| 设置/备份/导入导出 | engine 复用 | 待接 UI |

## 批次
1. 骨架+纯逻辑+测试（本批）
2. 引擎全量迁入+数据层
3. 内容页逐页+截图评审
4. 平台层全量+CI Setup 切换到 rewrite

## 抖音/Windows UX 学习销账（douyin-windows-ux-2027-01-02.md）
| 项 | 状态 |
|---|---|
| 左导航折叠（Ctrl+B/窄窗图标栏） | 骨架已入折叠，窄窗断点待内容批 |
| 命令表面 CommandBar+溢出、右键可达且别处可达 | 台账，内容页批逐页 |
| 拖拽直接操纵+释放区高亮 | 台账，板块/拖入批 |
| 标准快捷键 Ctrl+F/F5/Delete/F2/Esc/Enter 不改义 | Ctrl+F/K/B/Alt←→ 已入，其余内容批 |
| 焦点 Tab 组间/方向键组内/F6/焦点框 | 台账，列表批 |
| 标题栏 32/48、系统菜单、Snap/最小尺寸/断点 640/1008 | 平台批验证 |
| Mica 长驻/Acrylic 浮层/三主题 | 主题批 |
| 托盘/JumpList/协议/拖放入口先行 | 平台批（旧工程已有参考） |

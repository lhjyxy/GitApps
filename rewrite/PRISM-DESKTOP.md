# prism_ui 桌面支持核对（2027-01-02）

用户定版：组件跟手机端相同用 prism_ui，不用 Fluent。
上源 chen08209/prism_ui（GPL-3.0，pub 0.2.0），本地
third_party/prism_ui 同版。桌面件现成：

- NavigationSidebar（sidebar.dart）：展开 220/收起 48、
  windowControls 窗口按钮避让、overlay 展开、指示器动画
- ViewScope：size/isMobile/windowControls 桌面视口
- side_sheet、context_menu（右键/长按）、popup 菜单
- SearchField、ListRow、AlertDialog+showFloatingDialog、
  Switch、SkeletonText、ActivityIndicator、LoadingBar
- focus_keyboard/focus_arrow_keys 键盘焦点

rewrite 已换装：PrismApp+ViewScope+NavigationSidebar+
SearchField+ListRow+ContextMenuRegion+AlertDialog，
Material/Fluent 自绘删干净，排版桌面适配（左栏、
主从 3:2、预览默认首项、配额状态栏小字）。

图标：旧 ico 为梯形（安卓前景矢量原样），与用户参考图
方形大圆角不一致。已按参考图重生成方形圆角黑底白猫
白弧（猫/弧比例沿安卓矢量坐标），7 尺寸 ico+b64 同步
rewrite 与旧工程，包内 exe 资源抽验逐尺寸一致。

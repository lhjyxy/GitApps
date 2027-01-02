# 安卓↔Windows bug 同步台账（维修互通）

口径：底层引擎/数据/协议同源兼容共用，接口同名同义，修复双向同步；
上层 UI/操作/平台按 Windows 重做。安卓修 bug 或基层 bug → Windows
逐函数审对应函数同修+回归；Windows 发现基层 bug → 回报安卓同修。
不适合 Windows 的注明理由不硬同步。

| 日期 | 来源端 commit/版本 | 根因 | 涉及函数（双向映射） | Windows 处置 | 回归测试 |
|---|---|---|---|---|---|
| 2027-01-02 | 安卓 1.8.0.22 refresh_token 丢弃 | Device Flow 只存 access_token，约8h过期401掉登录 | github_auth 凭据束 ↔ rewrite 登录域（迁入中） | 旧工程已修完整凭据束+临过期刷新+401重试；rewrite 登录域逐函数迁时同口径登记 | 待登录域测试 |
| 2027-01-02 | 安卓 0.18 下载尾卡 | 尾块切分门槛/停滞判定过长 | downloader 尾切分64KB/停滞5s ↔ rewrite 下载域 | 迁入时逐函数核同参数 | 待下载域测试 |
| 2027-01-02 | 安卓搜索限流误报 0.14 | 预算/Token 未真带 | search_logic 预算24/8 ↔ rewrite 搜索域 | 迁入时逐函数核 | 待搜索域测试 |
| 2027-01-02 | Windows 自更新认 apk（用户截图 v1.8.0.17） | 自更新未按平台挑包 | update_logic ↔ 安卓不适用（安卓认 apk 正确） | Windows 只认 Setup>msi/msix>exe>windows zip；不回同步安卓，理由平台差异 | 下载域资产挑选测试 |
| 2027-01-02 | Windows WebView2 GraphicsCaptureSession 不支持 | 模拟机无图形捕获 | browser_windows ↔ 安卓不适用 | 降级渲染→人话+系统浏览器；不回同步 | 平台批 |

## 当前批排查（对照安卓最新修复清单）
安卓基线 1.8.0.22+（refresh/并行下载/更新规则/搜音乐星标分）：
三域迁入子任务逐函数对照，结论回填本表；未回填前不称已排查完。

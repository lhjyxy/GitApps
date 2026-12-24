# GitApps

开发者预览版 3.2.7（versionCode 17）· 作者 lhjyxy99（雪鉴憬潜）

GitHub 开源应用发现与安装工具（Android）：发现 / 搜索 / 详情 /
Release 下载安装 / 应用库自动识别与更新 / 收藏 / 设置 / 关于。

- 包名 `com.lhjyxy99.gitapps`，minSdk 28（Android 9），targetSdk 35，
  Android 12 着重优化。
- 数据源 `api.github-store.org/v1` 匿名只读；可选 GitHub 登录
  （Device Flow），收藏同步为星标，Token 只存本机加密存储、
  只直连 GitHub，绝不转发任何后端。
- 下载：多线程分片（1–32，默认 16）、断点续传、镜像自动切换；
  安装方式：自动（按优先级）/ 系统 / Root / Shizuku / Dhizuku / 第三方。
- 内置浏览器半屏打开、上滑全屏；软件自更新查本仓库最新 Release。

仓库：https://github.com/lhjyxy/GitApps
开发者：https://github.com/lhjyxy

## 许可证

GPL-3.0，见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
界面库 prism_ui v0.2.0（GPL-3.0）源码包含在 `third_party/prism_ui`；
功能与后端 API 用法对照 komi-store（Apache-2.0），未包含其代码。

## 说明

开发者预览版，未真机全量验证；签名证书 SHA-256 指纹
`cea14cda405b051ef59aafa35a2396eea3d54548a09c4ff408c1e446ac22ed52`。
APK 与源码校验和见 Release 的 SHA256SUMS。

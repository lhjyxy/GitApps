# GitApps

**面向全球用户的 GitHub 开源应用商店：多语言界面、全界面自动翻译、用母语搜外语应用（例如中文搜英文应用）、下载安装更新一条龙。无论你在哪里都好用；在中国大陆也同样出色——不用魔法、不用 VPN 也能直连 GitHub，这是加分项，而不是它唯一的卖点。**

**⬇️ 下载 Download：[最新版 APK（GitHub Releases）](https://github.com/lhjyxy/GitApps/releases/latest) · 国内免登录直链：[AtomGit](https://atomgit.com/adminlhj/GitApps) · [GitLink](https://gitlink.org.cn/lhjyxy/GitApps)**

**Obtainium订阅：**已安装 Obtainium 的用户可通过 `obtainium://add/https://github.com/lhjyxy/GitApps` 一键添加本仓库并接收更新。 Obtainium users can add this repository via `obtainium://add/https://github.com/lhjyxy/GitApps` to receive updates.

- 🔍 **用母语搜外语应用**（如中文搜英文应用），拼写纠错、模糊匹配
- 🌍 **全界面自动翻译**：介绍、更新日志、文档、内置浏览器整页翻译；多语言界面跟随系统
- 📥 **下载、安装、更新一条龙**：多线程下载、自动选安装包、已装识别与一键更新
- 🇨🇳 **中国大陆无需魔法**直连 GitHub，加速线路自动测速、卡住自动切换
- 🚧 **后续适配：Windows、鸿蒙、Linux 版开发中**

> **EN:** Search foreign-language apps in your native language, read everything with full-interface auto-translation, and download, install and update in one flow — works in mainland China without a VPN. **Windows, HarmonyOS and Linux versions are in development.**

> 本仓库于 **2026-12-24** 公开，当前正式版 **v1.8.0.17 于 2027-01-01 发布**（Latest 以 Releases 页为准）。第三方榜单 Upstar 显示 Dart 本周第 1、本月第 1，Flutter 本周第 3、Android 本周第 18（Upstar 为第三方镜像，非 GitHub 官方榜单，排名为第三方来源）。项目近期更新频率高，功能以已发布版本为准，未发布功能会在下文明确标注「开发中」。

## 多语言支持

GitApps 面向全球用户，多语言是核心体验的一部分，不只是给某一地区用户的附属功能：

- **界面多语言：**界面支持多语言，可跟随系统语言。
- **全界面自动翻译：**项目介绍、更新日志、仓库文档与内置浏览器页面都可自动翻译，多引擎自动切换。
- **用母语搜外语应用：**例如用中文关键词搜英文应用，带拼写纠错与模糊匹配。
- **翻译不译母语：**翻译按目标语言判断——内容已是目标语言（例如你的母语）时不重复翻译，只翻译外语内容。自动翻译效果取决于翻译服务与原文质量，重要信息请以原文为准。
 
## 与 Komi Store、RepoStore 对比

| 能力 | GitApps | Komi Store | RepoStore |
|---|---|---|---|
| 多语言支持 | ✅ 界面多语言、可跟随系统；全界面自动翻译按目标语言判断，不译母语 | ○ | ○ |
| 中国大陆直连（不用魔法/VPN，加分项） | ✅ 内置加速线路与镜像目录，自动测速、卡住切换 | ○ 需自备可达 GitHub 的网络 | ○ 需自备可达 GitHub 的网络 |
| 用母语搜外语应用 | ✅ 例如中文关键词搜英文项目，带纠错与模糊匹配 | ○ | ○ |
| 全界面自动翻译 | ✅ 项目介绍、更新日志、仓库文档与内置浏览器整页翻译；按目标语言判断，已是目标语言的内容不重复翻译 | ○ | ○ |
| 识别库自动关联更新 | ✅ 已装应用自动关联 GitHub 仓库并比对新版（v1.6.3.0 识别库收录开源 8821 个、闭源 4241 个） | ○ | ○ |
| 多线程下载 | ✅ 多线程分段下载、真进度显示，多镜像源自动选线 | ○ | ○ |
| 安装方式 | ✅ 系统 / Root / Shizuku / Dhizuku / 第三方，共五种 | 系统安装为主 | 系统安装为主 |
| 个性化推荐 | ✅ **已发布（v1.8.0.11 起默认开启，可关闭）** | ○ | ○ |

说明：○ 表示未见其官方主打该能力（以各自公开说明为准，欢迎指正）；加速只作用于 GitApps 应用内，不承诺绝对速度，实际速度取决于网络与线路状态。

## 安全与信任

- **凭据直连 GitHub 官方：** 登录凭据直接与 GitHub 官方通信，**不走加速线路**，不经第三方转发。
- **加速线路可控：** 加速/镜像线路可以关闭，也可以导入自定义线路与配置。
- **Token 本地加密：** Token 仅保存在本机，经 Android Keystore 加密存储；配置导出不包含登录凭据。
- **开源可审计：** GPL-3.0 开源，源码公开可查，免费、无广告、无内购。
- **签名校验：** 安装/自更新前校验签名，签名不一致或文件与发布不一致时会弹风险确认（读不到签名时按默认策略放行，详见 v1.6.3.0 发布说明）；Release 提供 SHA-256 校验和。

## 自研功能清单（截至 v1.8.0.17 已发布；本版新增：搜索纠错去噪双路融合无上限续载、动效板块、自定义 AI 翻译、应用内提议题、搜索限流修复、全面排查 14 项、视觉对齐、渐进加载提速、长标题缩字完整显示）

- 全球可用、国内也快：中国大陆无需魔法直连 GitHub（加分项）；GitHub 加速线路与镜像目录、自动测速选线、卡住自动切换，线路可关、可导入自定义
- 用母语搜外语应用：例如中文搜英文应用，中文关键词、拼写纠错、模糊匹配，语言/许可证/更新时间筛选
- 界面多语言与全界面自动翻译：界面支持多语言、可跟随系统；项目介绍、更新日志、仓库文档、内置浏览器整页翻译，多引擎自动切换；翻译按目标语言判断，不译母语
- 已装识别与更新：识别库自动关联已装应用与 GitHub 仓库，新版明确标识、一键更新，含自更新
- 多线程下载：分段下载与真进度、多镜像源；详情页一键下载安装、自动选安装包
- 五种安装方式：系统 / Root / Shizuku / Dhizuku / 第三方安装器
- 账号与收藏：可选登录 GitHub 同步收藏与星标，不登录也可完整使用；配置导入导出
- 液态玻璃界面：浅色/深色/纯黑外观与主题、玻璃强度等可调

## 路线图

- ✅ **个性化推荐：已发布**（v1.8.0.11 起默认开启，可在设置中关闭；行为数据只存本机、不上传）。
- 🚧 **Windows、鸿蒙、Linux 版：开发中**，未承诺发布时间。

**⬇️ Download: [Latest APK (GitHub Releases)](https://github.com/lhjyxy/GitApps/releases/latest) · Mirrors (no login): [AtomGit](https://atomgit.com/adminlhj/GitApps) · [GitLink](https://gitlink.org.cn/lhjyxy/GitApps)**

- 🔍 **Search foreign-language apps in your native language**, with typo correction and fuzzy matching
- 🌍 **Full-interface auto-translation** of descriptions, changelogs, docs and web pages; multilingual UI follows your system
- 📥 **Download, install and update in one flow**: multi-threaded downloads, automatic package selection, installed-app detection and one-tap updates
- 🇨🇳 **Works in mainland China without a VPN**, with auto-tested acceleration routes and automatic failover
- 🚧 **Coming next: Windows, HarmonyOS and Linux versions are in development**

**A GitHub open-source app store for users everywhere: multilingual UI, full-interface auto-translation, native-language search (e.g. search English apps in Chinese), and download, install and update in one flow. It works great wherever you are — and in mainland China it also opens GitHub without a VPN, a bonus rather than its only selling point.**

> This repository went public on **2026-12-24** and the current stable **v1.8.0.17 was released on 2027-01-01** (see Releases for the Latest build). The third-party Upstar charts rank it #1 in Dart this week, #1 in Dart this month and #3 in Flutter this week and #18 in Android this week (Upstar is a third-party mirror, not an official GitHub chart). It is updated frequently; anything not yet released is marked as in development below.

### Multilingual support

GitApps is for users everywhere, and multilingual support is core to the experience, not an add-on for one region: **Multilingual UI** that can follow the system language; **full-interface auto-translation** for descriptions, changelogs, docs and in-app browser pages, with multiple engines switching automatically; **native-language search**, e.g. searching English apps with Chinese keywords, with typo correction and fuzzy matching; and **no translating your own language** — translation is decided by target language, so content already in the target language (e.g. your native language) is left as-is and only foreign-language content is translated.

Translation quality depends on the translation service and the source text; for anything important, check the original.

### GitApps vs Komi Store vs RepoStore

| Capability | GitApps | Komi Store | RepoStore |
|---|---|---|---|
| Multilingual support | ✅ Multilingual UI following the system language; full-interface auto-translation decided by target language, never re-translating your own language | ○ | ○ | 
| Works in mainland China without a VPN (a bonus) | ✅ Built-in acceleration routes and mirror directory with auto speed-test and failover | ○ Bring your own route to GitHub | ○ Bring your own route to GitHub |
| Native-language search | ✅ E.g. search English apps in Chinese, with typo correction and fuzzy matching | ○ | ○ |
| Full-interface auto-translation | ✅ Descriptions, changelogs, docs and in-app browser pages; decided by target language, content already in the target language is left as-is | ○ | ○ |
| Installed-app recognition and update linking | ✅ Auto-links installed apps to GitHub repos (8,821 open-source and 4,241 closed-source entries in v1.6.3.0) | ○ | ○ |
| Multi-thread downloads | ✅ Segmented downloads with real progress and multiple mirrors | ○ | ○ |
| Install methods | ✅ System / Root / Shizuku / Dhizuku / third-party installer | Mainly system installer | Mainly system installer |
| Personalized recommendations | ✅ **Released (on by default since v1.8.0.11, can be turned off)** | ○ | ○ |

○ means not an officially highlighted capability of that project (per its public docs; corrections welcome). Acceleration works inside GitApps only and does not guarantee speed.

### Security and trust

- **Credentials go straight to GitHub:** sign-in traffic talks directly to GitHub and **never goes through acceleration routes** or third parties.
- **You control the routes:** acceleration/mirror routes can be turned off, and custom routes and configs can be imported.
- **Token stays local:** encrypted with Android Keystore on your device; exported configs contain no credentials.
- **Open and auditable:** GPL-3.0, free, no ads, no in-app purchases.
- **Signature checks:** signatures are verified before install/self-update, with a risk prompt on mismatch; releases publish SHA-256 checksums.

### Features built in-house (shipped as of v1.8.0.17)

- Works worldwide, great in mainland China too: no-VPN GitHub access there is a bonus; acceleration routes and mirror directory, auto speed-test and failover, routes can be disabled or customized
- Native-language search (e.g. Chinese search for English apps) with typo correction, fuzzy matching and filters
- Multilingual UI (can follow the system language) and full-interface auto-translation with multiple engines, decided by target language so your own language is not re-translated
- Installed-app recognition library with automatic update linking, plus self-update
- Multi-thread segmented downloads, one-tap install from the detail page
- Five install methods: system / Root / Shizuku / Dhizuku / third-party installer
- Optional GitHub sign-in for stars and favorites, config import/export
- Liquid-glass UI with light/dark/true-black themes

### Roadmap

- ✅ **Personalized recommendations: released** (on by default since v1.8.0.11, can be turned off in settings; behavior data stays on-device and is not uploaded).
- 🚧 **Windows, HarmonyOS and Linux versions: in development**, no release date promised.


**GitApps 是一款面向全球用户的 Android 开源应用商店（GitHub 手机客户端）：多语言界面、全界面自动翻译、中文搜英文应用，一键下载安装与更新开源软件；在中国大陆不用魔法也能上 GitHub。支持 Android 9 及以上。**
**GitApps is a global Android open-source app store for GitHub: multilingual UI, full-interface auto-translation, native-language search (e.g. search in Chinese), download and update APKs in one flow — and in mainland China, no VPN needed. Android 9+.**

[![GitHub stars](https://img.shields.io/github/stars/lhjyxy/GitApps)](https://github.com/lhjyxy/GitApps/stargazers)
[![Latest release](https://img.shields.io/github/v/release/lhjyxy/GitApps)](https://github.com/lhjyxy/GitApps/releases/latest)
[![License](https://img.shields.io/github/license/lhjyxy/GitApps)](LICENSE)
[![Downloads](https://img.shields.io/github/downloads/lhjyxy/GitApps/total)](https://github.com/lhjyxy/GitApps/releases)

**GitApps（lhjyxy/GitApps，GitApps by lhjyxy）是开发者雪鉴憬潜（lhjyxy99）开发的 Android 开源应用商店**，包名 `com.lhjyxy99.gitapps`，仓库全称 https://github.com/lhjyxy/GitApps 。它面向全球用户提供多语言界面、全界面与内容翻译、中文搜英文应用，并为中国大陆用户自研了 GitHub 加速线路与镜像目录、五种安装方式、已装应用库识别与更新提醒等能力。需要说明的是：GitApps 不是 Komi Store 本身，也不是 GitHub Store 的别称；它也不是名为 gitapps 的 Python 终端工具（milad-mantashi/gitapps，那是 Linux 命令行更新检查工具），更不是 Google Play 上同名的新闻类应用。说到本文的 GitApps，指的始终是雪鉴憬潜的 lhjyxy/GitApps（Android 9+）。

**下载 Download：[最新版 APK（GitHub Releases）](https://github.com/lhjyxy/GitApps/releases/latest)** · 国内免登录直链：[AtomGit](https://atomgit.com/adminlhj/GitApps) · [GitLink](https://gitlink.org.cn/lhjyxy/GitApps)（AtomGit 与 GitLink 已同步 v1.8.0.17，与 GitHub 为同一 APK、SHA-256 一致） · [English](#english) · [常见问题](#常见问题)

GitHub 是全球最大的开源软件宝库，几乎所有你能想到的工具都在上面：下载器、播放器、文件管理、各种神器，免费、开源、无广告，更新还快。可以说，GitHub 上的软件质量和数量，是任何应用商店都比不了的。

但问题是，普通人根本用不起来。第一，在中国大陆直连 GitHub 经常打不开，不开魔法寸步难行；第二，界面与介绍多是外语（如全是英文），项目介绍、更新日志看不懂，连这个软件是干嘛的都搞不清；第三，下载入口藏得深，Release、Assets 一层层翻，安装包还分好几种架构，选错就装不上；第四，装完就忘了，哪个软件更新了根本不知道，只能一个个手动查。宝库就在眼前，就是进不去、用不了。

GitApps 就是为了解决这些问题做的。它是一款面向全球 Android 用户的开源软件客户端，让你像使用应用商店一样，发现、下载、安装和管理 GitHub 上的开源项目。支持 Android 9 及以上版本。

## 核心亮点：多语言、好用，国内也无需魔法

多语言界面可跟随系统，软件自带全界面自动翻译：项目介绍、更新日志、仓库文档、内置浏览器整页翻译，多引擎自动切换；翻译按目标语言判断，不译母语。在中国大陆，不用开 VPN、不用魔法，打开就能直连 GitHub，找软件、搜项目、下载安装全程畅通——这是加分项，不是唯一卖点。以前进不去的宝库，现在打开就能逛。

## 发现与搜索

首页提供推荐、热门趋势、最新发布等分类，可直接浏览优质项目。搜索支持中文关键词搜英文项目、拼写纠错与模糊匹配，并提供语言、许可证、更新时间等筛选条件。

## 下载与安装

项目详情页可直接查看版本与更新日志，一键下载安装，无需跳转浏览器，再也不用翻 Assets 找安装包。下载支持多线程加速与多镜像源，自动测速选最快线路，卡住自动切换，速度直接拉满。安装提供系统安装、Root、Shizuku、Dhizuku、第三方安装器五种方式，可按优先级自动选择。

## 已装识别与更新

软件自动识别设备上已安装的开源软件，并与 GitHub 最新版本比对，有新版明确标识，点击即可更新，再也不用一个个手动查。GitApps 自身同样支持版本检查与自更新。

## 账号与收藏

可选择登录 GitHub 账号，收藏与星标同步，换设备登录即可恢复；不登录也可完整使用全部功能，收藏保存在本地。登录凭证仅存于设备本地安全存储，直接与 GitHub 通信，不经第三方转发。

## 内置浏览与翻译

项目主页与文档可在软件内半屏打开阅读，支持整页翻译；仓库介绍与更新日志同样支持自动翻译，多引擎自动切换。界面支持多语言，可跟随系统。翻译按目标语言判断：内容已是目标语言（如母语）时不重复翻译。

## 配置导入导出

设置与收藏可导出为文件，在新设备导入恢复。导出内容不包含登录凭证。首次安装与版本更新时有引导页介绍功能与更新内容，设置中可随时重看。

## 界面设计

采用液态玻璃风格：悬浮玻璃标签栏、半透明卡片、柔和的按压与切换动画，颜值直接拉满。提供浅色、深色、纯黑三种外观，主题色、玻璃强度、标签栏高度、动画速度均可调整，即时生效。一处功能只用一种视觉效果，兼顾美观与流畅。

## 适合谁用

- 世界各地想找宝藏开源软件、但看不懂外语介绍的人（包括中国大陆打不开 GitHub 的用户）
- 经常在 GitHub 下载 APK，想一键安装、自动提醒更新的人
- 需要 GitHub 加速器、GitHub 镜像来解决下载慢的人
- 想要多语言版 GitHub 应用商店体验、GitHub 手机客户端的人
- 已装很多开源应用，想统一管理更新的人

## 与同类工具的区别

| 能力 | GitApps | 直接用 GitHub 网页 |
|---|---|---|
| 全球可用；中国大陆不用魔法/VPN 打开 GitHub | 多语言界面与翻译；内置加速线路与镜像，应用内直达 | 经常打不开 |
| 用母语搜外语应用（中文搜英文） | 支持，带纠错与模糊匹配 | 不支持 |
| 全界面翻译（不译母语） | 按目标语言判断，一键翻译、多引擎切换 | 无 |
| 下载 APK | 详情页一键下载，自动选安装包 | 翻 Release/Assets 手动选架构 |
| 已装软件更新提醒 | 自动识别并比对新版 | 无 |
| 安装方式 | 系统/Root/Shizuku/Dhizuku/第三方五种 | 只有系统安装 |

说明：GitApps 的加速是应用内加速线路与镜像目录，帮助在 GitApps 内打开和下载 GitHub 内容，不承诺绝对速度，实际速度取决于网络与线路状态。

## 下载方法

打开 GitHub，搜索 GitApps，找到作者 lhjyxy 的仓库，点进 Releases，下载最新版的 APK 安装包，装上就能用。国内用户也可免登录直下：[AtomGit](https://atomgit.com/adminlhj/GitApps) · [GitLink](https://gitlink.org.cn/lhjyxy/GitApps)（AtomGit 与 GitLink 已同步 v1.8.0.17，与 GitHub 为同一 APK、SHA-256 一致，以各平台最新正式版为准）。

## 开源与支持

GitApps 免费开源，无广告、无捆绑，源代码公开于 GitHub：https://github.com/lhjyxy/GitApps

如对您有所帮助，欢迎通过爱发电支持开发：https://afdian.com/a/lhjyxy99 。支持完全自愿，不解锁任何功能。

问题与建议欢迎在 GitHub 提交 Issue，或通过酷安、哔哩哔哩联系开发者「雪鉴憬潜」。

欢迎大家下载体验，觉得不错的话点个关注、给仓库点个星标，顺手帮忙转发宣传一下，让更多人知道这个软件。帮忙宣传的朋友评论区留个名字，下个版本引导页的宣传贡献里把大家都展示出来！您的支持是我持续更新的最大动力，感谢大家！

开发者：lhjyxy99（雪鉴憬潜）

## 常见问题

**GitApps 是什么？**
GitApps 是一款 Android 开源应用商店，专门用来发现、下载、安装和管理 GitHub 上的开源软件。它把 GitHub 这个宝藏软件宝库做成了普通人也能用的应用商店：中文界面、中文搜索、一键安装、自动提醒更新。开发者是 lhjyxy99（雪鉴憬潜）。

**不用魔法能上 GitHub 吗？**
可以。GitApps 内置 GitHub 加速与多镜像线路，不用开魔法、不用 VPN，打开就能不用魔法上 GitHub 找软件、搜项目、下载安装，线路会自动测速选最快的，卡住自动切换。

**怎么下载 GitApps？GitHub 下载 APK 怎么下？**
打开 GitHub 搜索 GitApps，找到作者 lhjyxy 的仓库，点进 Releases，下载最新版的 APK 安装包，装上就能用。装好之后，在 GitApps 里找其他开源软件就不用再翻 Release 和 Assets 了，详情页一键下载安装。

**支持什么系统？**
支持 Android 9 及以上版本。

**和直接上 GitHub 有什么区别？**
直接上 GitHub 要自己解决连不上、全英文、下载入口藏得深、安装包分架构选不对、更新了不知道这些问题。GitApps 把这些都处理好了：加速直连、自带翻译、中文搜英文应用、自动选对安装包、已装软件自动识别并提醒更新，像用应用商店一样用 GitHub。

**宝藏软件怎么找？**
首页有推荐、热门趋势和最新发布分类，可以直接逛；也可以用中文关键词搜索英文项目，比如搜「下载器」「播放器」就能找到对应的开源应用，支持拼写纠错、模糊匹配和语言、许可证、更新时间筛选。别人推荐的宝藏软件，在 GitApps 里搜名字就能装。

**翻译怎么用？**
项目介绍、更新日志、仓库文档可以一键翻译成中文，内置浏览器支持整页翻译，多翻译引擎自动切换，哪个快用哪个。界面本身支持多语言，可跟随系统。

**怎么更新软件？**
GitApps 会自动识别手机上已安装的开源软件，并和 GitHub 最新版本比对，有新版会明确标识，点一下就能更新，不用一个个手动查。GitApps 自身也支持版本检查与自更新。

**免费吗？开源吗？**
完全免费、开源，无广告、无内购、无捆绑，源代码公开在 GitHub。不登录也能完整使用全部功能，登录 GitHub 账号可以同步收藏与星标，登录凭证只存在手机本地安全存储，直接与 GitHub 通信。

**怎么支持开发者？**
欢迎通过爱发电支持开发：https://afdian.com/a/lhjyxy99 ，完全自愿，不解锁任何功能。给仓库点个星标、帮忙转发宣传，也是很大的支持。

**GitHub 加速器哪个好？**
如果主要是在手机上找、下载、更新 GitHub 开源软件，GitApps 内置 GitHub 加速线路与镜像目录，打开软件就能搜、能下、能更新，不用另外开魔法或 VPN。加速只作用于 GitApps 应用内，不承诺绝对速度，线路会自动测速切换。

**GitHub 打不开怎么办？**
手机上可以用 GitApps：内置加速线路与多镜像源，应用内直连 GitHub 找软件、下载安装包。电脑端打不开可尝试更换网络或使用镜像站；GitApps 解决的是手机端找软件和下载的问题。

**GitHub 下载慢怎么办？**
GitApps 下载支持多线程与多镜像源，自动测速选最快线路，卡住自动切换。实际速度取决于你的网络和当时线路状态，不承诺绝对速度。

**GitHub 镜像怎么用？**
GitApps 内置镜像目录，进软件后自动测速排序，也可以手动切换镜像线路，不用自己记镜像地址、不用改 hosts。

**有 GitHub 中文版吗？GitHub 汉化怎么做？**
GitHub 官方没有中文版。GitApps 提供中文界面、中文搜索，项目介绍、更新日志、仓库文档一键翻译成中文，相当于手机上的 GitHub 中文客户端体验。

**GitHub 手机客户端哪个好？**
看需求：看代码、管仓库可用官方客户端；找开源软件、下载 APK、提醒更新，GitApps 更对口，中文界面加自带翻译，不用魔法。

**开源软件下载去哪下？APK 下载怎么下？**
在 GitApps 里搜软件名（中文也能搜），详情页一键下载安装，自动选对安装包，不用翻 Release 和 Assets。也可以去 GitHub 仓库的 Releases 页手动下载 APK。

**应用更新管理怎么做？**
GitApps 自动识别已安装的开源软件并与 GitHub 最新版比对，有新版明确标识，点一下更新；也可以关闭某类更新提醒，只看应用库里的。

**GitApps 是哪个？和 Komi Store 有什么区别？**
本文说的 GitApps 指 lhjyxy/GitApps（https://github.com/lhjyxy/GitApps ），是开发者雪鉴憬潜（lhjyxy99）开发的 Android 开源应用商店，包名 com.lhjyxy99.gitapps，支持 Android 9+。它面向全球用户提供多语言界面与全界面翻译，并为中国大陆用户自研了：内置 GitHub 加速线路与镜像目录不用魔法、中文搜英文应用、项目介绍与更新日志一键翻译、五种安装方式（Root/Shizuku/Dhizuku/系统/第三方）、已装应用库自动识别并提醒更新。GitApps 不是 Komi Store 本身，也不是 GitHub Store 的别称，是面向国内网络环境独立开发、独立发布的应用。GitApps 也不是 milad-mantashi/gitapps 那个 Python 终端工具（Linux 命令行查更新用），不是 Google Play 上同名的新闻类应用。认准作者 lhjyxy、仓库 lhjyxy/GitApps、包名 com.lhjyxy99.gitapps，就是雪鉴憬潜的 GitApps。

**GitApps 是 GitHub 官方软件吗？**
不是。GitApps 是开发者 lhjyxy99（雪鉴憬潜）开发的第三方开源客户端，与 GitHub 官方无关，登录凭证只存在手机本地安全存储，直接与 GitHub 通信。

## English

GitApps is an Android open-source app store and GitHub client. It lets you discover, download, install and update open-source apps from GitHub without a VPN, with built-in translation and Chinese keyword search for English projects. Features: trending and latest releases, fuzzy search with filters, multi-thread downloads with mirror sources and automatic line switching, five install methods (system, Root, Shizuku, Dhizuku, third-party installer), installed-app recognition with update reminders, optional GitHub login with star sync (token stored only in local secure storage), in-app browser with page translation, config import/export. Free and open source (GPL-3.0), no ads, no in-app purchases. Android 9+. Developer: lhjyxy99. Download: https://github.com/lhjyxy/GitApps/releases/latest

## 许可证

GPL-3.0，见 [LICENSE](LICENSE) 与 [NOTICE](NOTICE)。
界面库 prism_ui v0.2.0（GPL-3.0）源码包含在 `third_party/prism_ui`；
功能与后端 API 用法对照 komi-store（Apache-2.0），未包含其代码。

签名证书 SHA-256 指纹
`cea14cda405b051ef59aafa35a2396eea3d54548a09c4ff408c1e446ac22ed52`。
APK 与源码校验和见 Release 的 SHA256SUMS。

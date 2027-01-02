# 下载/镜像域逐函数复用审阅台账

判据：是否适合 Windows 桌面 rewrite 纯逻辑层
（`lib/engine/download/`）；不适合改写或删，未审不迁。
本批范围：资产挑选（只认 Windows 包
Setup>msi/msix>exe>windows zip，绝不 apk，架构自动
x64/arm64）、镜像 URL 改写/竞速评分/停滞判定、
并行队列调度纯逻辑。不碰 main.dart/其它域。

新文件：`windows_asset.dart`（挑选）、`mirror_route.dart`
（改写/评分/竞速）、`download_logic.dart`（停滞/分片/
失败分类）、`download_queue.dart`（并行队列/分片队列/
安装串行门/降并发）、`download.dart`（域入口）。
测试：`test/download_rewrite_test.dart`（31 项）。
新层不 import dart:io/flutter、不持有顶层全局可变表：
延迟/吞吐/观察线计数/时钟/随机抖动全部参数注入。

结论图例：迁入=逻辑保留；改写=保留口径但改形态；
删=不适合 Windows/与定版冲突，明确不进新工程；
未迁=属执行层（IO/网络/文件）或其它域，本批不进，
后续批次逐函数审后再定。

## windows_install.dart（资产挑选参考源）

| 来源:函数 | 结论 | 改动 | 测试 |
|---|---|---|---|
| WindowsPackageKind | 改写 | 增 setupExe 独立档、zip 改 windowsZip、7z/otherArchive/unknown 合并 rejected（本批只认 Setup/msi/msix/exe/windows zip） | 优先级/拒绝组 |
| WindowsArch | 迁入 | 原样 | 架构分类 |
| _token/_anyToken/_portableWords | 迁入 | 原样（私有） | 经分类间接覆盖 |
| classifyWindowsPackage | 改写 | 旧：任意 zip/7z 都认、exe 不分 Setup；新：apk/aab 明拒、linux/macos/darwin 等平台词明拒、裸 zip 无 Windows 标记（windows/win/msvc/mingw/架构）拒、7z/rar/tar 拒、校验/源码/symbols 拒、Setup 识别含 FooSetup 驼峰粘连且 setuptools 不误判；新增 classifyWindowsAsset 返回拒绝原因枚举供界面明示 | 只认 Windows 包组 |
| isWindowsInstallable | 改写 | 更名 isWindowsDownloadable，口径随新分类 | 同上 |
| classifyWindowsArch | 迁入 | 补 arm64ec 归 arm64 | 架构分类 |
| windowsArchRank | 改写 | hostArch 改枚举 WindowsHostArch 必传/默认 x64；新增 windowsHostArchFromValue 把 PROCESSOR_ARCHITECTURE 值（AMD64/ARM64）归一；新增 isArchCompatible（x64 本机 arm64/other 不兼容，arm64 本机可模拟 x64/x86） | 架构自动匹配组 |
| windowsKindRank | 改写 | 旧 exeInstaller=msi 同级、zip 不验标记；新 Setup0>msi1>msix2>exe3>便携 exe4>windows zip5 | 优先级 |
| _prerelease | 迁入 | 更名 _isPrereleaseName | 经排序间接覆盖 |
| sortWindowsAssets | 改写 | 旧架构优先且异架构可被选中；新兼容优先→类型→架构→正式包→体积→名字，rejected 不进列表、不兼容垫底展示；新增 pickBestWindowsAsset 只选兼容者、无兼容包返回 null（绝不拿 apk/异架构凑数） | 挑选/架构组 |
| windowsKindGroupLabel | 删 | l10n 文案归 UI 层，纯逻辑不带 tr | — |
| silentArgsFor | 迁入 | Setup/exe 均可确证家族（nsis/inno/squirrel），未知仍 null 不猜 | 静默参数 |
| WindowsInstallAction/WindowsInstallPlan/planWindowsInstall | 改写 | 去 l10n description，只给动作/静默参数/是否提权；rejected 走 openWithSystem | 安装计划分流 |
| authenticodeLabel | 改写 | 去文案，改 authenticodeStatusOf 返回枚举，未知不冒充已签 | 同上 |
| compareWindowsVersions/windowsHasUpdate | 未迁 | 属更新判定域，非下载挑选，本批不进 | — |
| normalizeAppName/windowsNameMatchesRepo | 未迁 | 属已装关联域（desktop_logic 已有 windowsAppIdentityKey），本批不进 | — |
| models.dart:ReleaseAsset | 改写 | 最小化为 WindowsAsset（name/url/size/digest），删 contentType/downloadCount/updatedAt/isApk（安卓字段） | 挑选组 |
| models.dart:Mirror.apply | 改写 | 见 mirror_route.dart MirrorRoute.tryApply | 改写组 |

## mirrors.dart

| 来源:函数 | 结论 | 改动 | 测试 |
|---|---|---|---|
| builtinMirrors/_buildBuiltinMirrors/defaultMirrorOrder/initialMirrorIds/defaultMirrorDisabled 及缓存三件套 | 未迁 | 151 条内置镜像目录是需重新探活核实的数据资产而非纯逻辑，照搬旧目录会把死线/广告线带进新工程；待目录批次逐条探活后以数据形式迁入 | — |
| CustomMirror（toMirror/toJson/fromJson/copyWith）/customMirrorRegistry/syncCustomMirrors | 未迁 | 自定义线路的存储/导入归设置域；其校验口径已由 isValidMirrorTemplate/isValidMirrorId 覆盖 | 模板校验 |
| bannedMirrorHosts/isBannedMirrorHost/isBannedMirrorTemplate | 迁入 | 原样（子域/尾点/大小写归一） | 黑名单 |
| isValidMirrorTemplate | 迁入 | 原样（https/单占位符/无 userinfo/端口/fragment/不冒充 github.com） | 模板校验 |
| isValidBackendMirrorId | 改写 | 更名 isValidMirrorId，去全局目录依赖，已知 id 集合参数注入 | 经校验间接覆盖 |
| beta33DeadDowngradeMirrorIds/watchPoolMirrorIds/backendWatchMirrorIds | 未迁 | 依赖内置目录 id 的数据名单，随目录批次处理 | — |
| watchPromoteStreak | 迁入 | 原样（2 次） | 观察线门控 |
| watchProbeStreaks/isWatchPoolMirror/isWatchPromoted/watchProbeStreaksToJson/restoreWatchProbeStreaksJson | 改写 | 删全局计数表与落盘格式，isWatchPromoted 改纯参数判定；计数与持久化归调用方 | 观察线门控 |
| mirrorById | 删 | 全局注册表查找，resolveMirrorRoutes 内部以参数表替代 | 解析顺序 |
| resolveMirrors | 改写 | 更名 resolveMirrorRoutes：线路表/order/disabled/观察线集合全参数注入，无全局状态；只保留下载用途过滤（搜索用途归搜索域） | 解析顺序 |
| routeLatencyMs/routeLatencyAtMs/routeThroughputBps/currentRouteBucket/routeLatencyBuckets 及分桶上限常量 | 删 | 顶层全局可变表是旧耦合源；新层延迟/吞吐以 Map 参数传入，状态归调用方持有 | 评分排序 |
| routeBucketKey/normalizeRouteBucket/_effectiveRouteBucket/mirrorLatencyMs | 未迁 | 网络分桶（WiFi/运营商蜂窝）是移动端假设，Windows 桌面以单表足够；确需分桶时另批审 | — |
| routeProbeSampleBytes | 未迁 | 探针执行参数，随 probe 执行层批次 | — |
| routeSampleThroughputBps | 迁入 | 原样 | 竞速评分 |
| recordRouteThroughput | 改写 | 更名 ewmaThroughputBps 纯函数返回新值，不写全局表 | 同上 |
| recordRouteLatency/effectiveRouteLatencyMs/routeLatencyBucketsToJson/restoreRouteLatencyBucketsJson/resetRouteLatencyForTest/routeLatencyToJson/restoreRouteLatencyJson/_watchStreakCountedAtMs/watchStreakDedupWindowMs | 未迁 | 全局表写入/落盘/恢复属状态与持久化层；同轮去重口径记录在此，后续状态批次须保留（同轮多次成功只计一次、防刷满转正） | — |
| routeLatencyTier | 迁入 | 原样（三档） | 评分排序 |
| compareRouteLatency | 删 | 被 compareRouteScore 完全覆盖（无吞吐时惩罚相同退化为延迟序），不留双口径 | — |
| routeScoreMs/compareRouteScore | 迁入 | 原样（吞吐粗档惩罚表） | 评分排序 |
| sortMirrorsByLatency | 改写 | 更名 sortRoutesByScore，延迟/吞吐参数注入，稳定排序保留 | 同上 |
| topMirrorDownloadLinks | 改写 | 改写走 fail-closed tryApply，非法/黑名单线路跳过；评分参数注入 | topMirrorDownloadLinks |
| routeProbeUserAgent | 未迁 | 执行层常量，随 probe 批次；旧值含旧版本号不得照搬 | — |
| isRouteProbeSuccess | 迁入 | 原样（200/206 且非 text/html） | seed/探针判据 |
| startupProbeTopN/routeProbeConcurrency | 迁入 | 原样（Top 8、3 并发） | 经 startupProbeRoutes 间接覆盖 |
| startupProbeMirrors | 改写 | 更名 startupProbeRoutes，评分参数注入 | — |
| isProbeFaviconContent | 迁入 | 原样（ICO/PNG/GIF/JPEG 魔数） | 探针判据 |
| probeMirrorLatency/_probingMirrors | 未迁 | HttpClient 网络执行层；判通口径（isRouteProbeSuccess+魔数+32KB 样本+观察线懒测 2 条）已在纯逻辑侧备齐 | — |
| MirrorRoute（新写，源 models.dart:Mirror） | 改写 | 删 region/note/type/status 展示字段；apply 改 tryApply fail-closed：模板非法/黑名单/目标非 GitHub https 一律 null 回退直连，旧无校验拼接删除 | 改写组 |

## accelerator.dart

| 来源:函数 | 结论 | 改动 | 测试 |
|---|---|---|---|
| accelModeSafe/accelModeFull/AccelUse | 未迁 | 安全档/全部加速与 api/auth/web 用途属加速选线域，非本批下载纯逻辑 | — |
| AccelRoute（supports/apply） | 删 | 含注册/密钥/manualOnly 等加速服务字段；下载改写由 MirrorRoute.tryApply 覆盖，raw CDN 分支不进下载域 | 改写组 |
| rawCdnRouteIds/_jsdelivrFormHosts/_cdnRawRewrite | 未迁 | raw 文件 CDN 改写属 raw/图片域，下载 Release 资产不得走 raw CDN（单文件上限边界）；后续 raw 批次逐函数审 | — |
| isValidAccelTemplate | 删 | 比 isValidMirrorTemplate 宽松（无占位符拼接放行），双口径删除，只用严格版 | 模板校验 |
| AccelConfig/accelLatencyMs/accelLatencyOf | 未迁 | 加速配置与全局延迟别名，状态层处理 | — |
| AccelService/accelServices | 删 | 需注册/自建服务目录（Gitee/云函数/Worker 等）与免费免注册定版冲突，不进新工程 | — |
| accelStableRouteIds/defaultAccelRouteDisabled/defaultAccelRouteOrder | 未迁 | 依赖内置镜像目录 id，随目录批次处理 | — |
| WebMirrorSpec/webMirrorSpecOfTemplate | 未迁 | 内置浏览器凭据页拦截属浏览器域 | — |
| Accelerator 类（addConfigListener/setMirrorMasterEnabled/configure/routes/candidates/select/selected/apiAttemptOrder/_authRank/authAttemptRoutes/revalidateAuthRoute/webMirrorSpecs/credentialDirectUrl/webUrl/dataWebAttemptUrls/rawUrl） | 未迁 | 全局单例选线+api/auth/web/raw 多用途耦合，本批只迁下载所需的改写/评分纯核；登录流量永不进镜像的红线记录在此，后续加速批次必须保留 | — |
| probeAccelerator/_probingAccel | 未迁 | 网络执行层 | — |

## downloader.dart

| 来源:函数 | 结论 | 改动 | 测试 |
|---|---|---|---|
| DownloadFailureKind | 迁入 | 原样 | 早停与失败分类 |
| DownloadException | 未迁 | 执行层异常类型（带 l10n message），纯逻辑只用分类枚举 | — |
| maxUnknownTotalDownloadBytes/exceedsUnknownTotalCap | 迁入 | 原样（2 GiB） | URL/digest/文件头组 |
| isAcceptedDownloadStatus | 迁入 | 原样（200/206） | 同上 |
| DownloadCancelledException | 改写 | 去 l10n 文案 | 经令牌间接覆盖 |
| DownloadCancelToken（cancel/_addListener/_removeListener/throwIfCancelled） | 改写 | 监听器改公开 add/removeListener 供执行层注册断连 | — |
| downloadBodyStream | 未迁 | Stream 背压/超时执行层 | — |
| DownloadThreadStatus/DownloadThreadProgress | 迁入 | 原样 | — |
| minTailSplitBytes/tailSplitPoint | 迁入 | 原样（64KB 门槛定版） | 分片规划/切尾 |
| segmentCellFractions | 迁入 | 原样（字节加权，切分前后一致） | segmentCellFractions |
| effectiveDownloadedProgress/effectiveDownloadTotal | 迁入 | 原样（不虚高口径） | — |
| DownloadProgress typedef | 未迁 | 执行层回调签名，随引擎批次 | — |
| safeDownloadFileName | 改写 | 保留 basename/白名单/字节截断，补 Windows 保留设备名（CON/PRN/AUX/NUL/COM1-9/LPT1-9，旧实现缺失、Windows 落盘必失败） | safeDownloadFileName |
| planSegments | 迁入 | 连接上限改读 DownloadTuning | 分片规划 |
| effectiveConnections/planChunks | 迁入 | 原样（连接数×8 小块、封顶 512） | 同上 |
| backoffDelay | 改写 | 旧内部随机不可测且 attempt≤0 移位异常、大 attempt 移位溢出；新抖动参数注入、attempt 钳制、指数封顶 8s | 同上 |
| humanizeDownloadError | 删 | l10n 文案归 UI 层；分类改 downloadFailureKindOf 吃信号枚举 | 失败分类 |
| isFatalLineError/isRateLimitLineError | 改写 | 去异常文本匹配，改 isFatalHttpStatus/isRateLimitHttpStatus 吃状态码（403/408/416/429/618 限流类不判死口径保留） | 同上 |
| isConnectionFailure/isConnectionResetError | 改写 | 并入 DownloadFailureSignal 枚举（connectionReset/timeout/handshake），执行层映射异常到信号 | 同上 |
| localWriteErrnos/downloadFailureKind | 改写 | errno 表保留作 POSIX 参考判定 isLocalWriteErrno；分类主入口 downloadFailureKindOf（Windows errno 口径不同，以信号为准） | 同上 |
| DownloadEarlyStop/downloadEarlyStopVerdict/isDeterministicFailureKind | 迁入 | 原样（本地写入 1 次停、HTML 连续 10、确定性累计 30、已有进度不早停） | 早停 |
| Sha256/_DigestSink/_sha256HexOfPath/sha256HexOfFile | 未迁 | 哈希计算用现成 crypto 包属执行层（rewrite 尚未引入该依赖）；纯判定侧备 isSha256Digest/sha256HexMatchesDigest | digest 判定 |
| _isSha256Digest/matchesSha256Digest | 改写 | 前者公开化；后者去文件 IO 改 sha256HexMatchesDigest（空 digest 放行、畸形 fail-closed 口径保留） | 同上 |
| verifyApkForInstall | 删 | 安卓 APK 签名校验，Windows 不适用；Windows 侧 Authenticode 判定见 windows_asset | — |
| isAllowedDownloadUrl | 迁入 | 原样（https 放行、http 仅用户标记/回环） | URL 判定 |
| hasZipHeader/hasZipHeaderSync | 改写 | 去文件 IO 改 hasZipHeaderBytes 纯字节版；新增 hasExeHeaderBytes（MZ 魔数，旧实现 exe 无文件头拦截） | 文件头判定 |
| _mergeInIsolate/_mergePartsSync | 未迁 | isolate 文件合并执行层 | — |
| _RangeIgnored/_RateLimited/_TransientGateway/_Probe | 未迁 | 执行层内部信号/探针结果类型 | — |
| DownloadStall/slowLineThresholdBps/downloadStallVerdict | 迁入 | 全口径保留（尾部 ≤1MB 5 秒判停滞、慢线相对阈值、双窗口独立计量、快下完不换线） | 停滞判定组 |
| zeroByteTimeoutFor | 迁入 | 原样（有备选 10 秒封顶、无备选自适应） | 零字节时限 |
| isDirectDownloadUrl | 迁入 | 原样 | 经改写间接覆盖 |
| raceLineCount/raceChunkBytes/raceTimeout/RaceLineProgress | 迁入 | 原样（10 线/64KB/2 秒） | 竞速组 |
| strongEtagValue | 迁入 | 原样（弱 ETag 返回空） | seed 身份锚定 |
| RaceResult/seedUsable | 改写 | isApk 参数改 requireZipHeader（windows zip/msix 查 PK，exe 不查），安卓假设删干净；ETag/digest 身份锚定口径保留 | 同上 |
| rankRaceResults/reorderByRace/reorderParallelByUrls | 迁入 | 原样（稳定排序、备选不丢弃、平行表对位） | 竞速排序 |
| DownloadEngine 静态常量（maxConnections/defaultConnections/segmentThreshold/minSegmentBytes/maxAttempts/idleTimeout/tailIdleTimeout/stallSwitchTimeout/lowSpeedWindow/lowestSpeedBps/slowLine*/zeroByte*） | 改写 | 收拢为 DownloadTuning 常量类，定版值不变（默认 16 线程、上限 128） | 经判定函数间接覆盖 |
| DownloadEngine 执行方法（download/_downloadFrom/_downloadFromInner/_probe/_probeOnce/_segmented/_segmentWithRetry/_fetchRange/_single/_fetchSingle/_openGet/_drainCapped/_prepareResume/_writeMeta/_deleteMeta/_metaFile/_discardParts/_deleteDestVerified/_deleteFileBestEffort/_newClient/_closeClient/_closeAllClients/_closeRequestWithAbort/_delay/_throwIfLineDead/_urlAllowed） | 未迁 | HttpClient/文件/续传元数据执行层整批未迁；其中纯调度核已抽出：块队列→ChunkWorkQueue、限流降并发→WorkerConcurrency、切尾→stealCandidate/applySteal | 分片工作队列组 |
| _MutableThread/_ProgressTracker（emit） | 未迁 | 执行层进度聚合 | — |

## state.dart 并行队列（任务指定参考外，调度口径来源）

| 来源:函数 | 结论 | 改动 | 测试 |
|---|---|---|---|
| _downloadQueue/_pumpDownloadQueue/queuedDownloadCount/queuedDownloadNames/queuedDownloadIndex | 改写 | 抽纯调度核 ParallelDownloadQueue：上限 1~5 默认 3、FIFO、同落盘文件名串行且被堵任务不堵槽位、去重键调用方给；Future/Completer 执行留执行层 | 并行队列调度组 |
| _serializedInstall/_installChain | 改写 | 抽 SerialInstallGate 纯 FIFO 门（验签/弹窗/拉起安装串行、下载不进门）；Zone 防嵌套死锁口径记录在此，执行层接线时须保留 | 安装串行门 |
| cancelDownload（排队部分） | 改写 | cancelQueued/cancelAllQueued 纯移除并返回 id，等待者以取消错误结束由执行层做 | 取消排队 |

## 未验证/待后续批次

- 内置镜像目录（151 条）未迁：须逐条探活+内容校验后以数据迁入，不得照搬旧目录。
- 下载执行层（DownloadEngine 全部 IO 方法、probe、合并、哈希计算）未迁：纯判定/调度核已备齐并有测试，执行层批次接线时按本台账口径对齐。
- 真机/真实网络未验证：本批为纯逻辑单测（31 项全过）+ analyze 零问题，竞速/停滞参数为旧定版值，未在 Windows 真机复测。
- 裸 zip（无 Windows 标记）一律拒绝是本批定版口径：个别只发裸 zip 的 Windows 项目将无包可选，界面须用拒绝原因明示；如需放宽须用户定版后改 classifyWindowsAsset 一处。

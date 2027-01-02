# 搜索域复用逐函数审阅台账（Windows rewrite）

判据：纯逻辑、无 UI/平台依赖才迁；安卓残留/平台假设改写为 Windows 口径或删；
未审不迁。目标目录 `rewrite/lib/engine/search/`，测试
`rewrite/test/search_rewrite_test.dart`（29 项全过，analyze 零问题）。

## 新写（解耦件）

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| （新写）search_repo.dart:SearchRepo | 旧 search_logic 依赖 engine/models.dart 的 Repo（含安卓签名/manifest/包名字段），不适合 Windows | 只留搜索字段；hasAndroidInstaller 位置换 hasWindowsInstaller/installerUnknown；实现 FilterableRepo；repoName getter 对齐旧口径 | 全文件作夹具 |
| （新写）search_logic.dart:queryExpansionTerms 的 extraTerms 参数 | 旧版内置 TranslationExpander 词典（本批未迁） | 只走概念词典 + 调用方注入 extraTerms，翻译层迁入后从此注入 | queryExpansionTerms 走概念词典+注入 |

## lib/search/fuzzy_scorer.dart → engine/search/fuzzy_scorer.dart（原样迁）

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| fuzzy_scorer.dart:FuzzyMatch | 纯数据，无平台假设 | 无 | 子序列命中 |
| fuzzy_scorer.dart:FuzzyScorer.subsequence | 纯函数，桌面键盘搜索同样适用 | 无 | 子序列命中与词首加分 |
| fuzzy_scorer.dart:FuzzyScorer.maxTyposFor | 纯函数 | 无 | 容错分档 |
| fuzzy_scorer.dart:FuzzyScorer.boundedEditDistance | 纯函数 | 无 | 换位计1/超限 |
| fuzzy_scorer.dart:FuzzyScorer.typoCount | 纯函数 | 无 | 前缀0错/短词零容错 |
| fuzzy_scorer.dart:TypoSuggester.addTerm/addTerms/vocabularySize/_deleteVariants/suggest | 纯逻辑（SymSpell 思想自写） | 无 | 纠错提示按距离/词频 |

## lib/search/search_filters.dart → engine/search/search_filters.dart（原样迁）

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| search_filters.dart:RemoteSearchSort/ForkFilter/SearchField/OwnerType | GitHub qualifier 枚举，平台无关 | 无 | 查询拼装 |
| search_filters.dart:FilterableRepo | 最小字段视图，解耦设计可直接用 | 无（SearchRepo 实现之） | matchesLocal |
| search_filters.dart:SearchFilters 构造校验/isEmpty/activeCount | 纯逻辑 | 无 | 构造校验 |
| search_filters.dart:SearchFilters.matchesLocal | 本地/远程同语义，平台无关 | 无 | matchesLocal 与远程同语义 |
| search_filters.dart:SearchFilters.copyWith/toJson/fromJson/==/hashCode/_listEq | 纯逻辑可持久化 | 无 | JSON 往返 |

## lib/search/github_query_builder.dart → engine/search/github_query_builder.dart

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| github_query_builder.dart:GitHubSearchRequest（cacheKey/toQueryParameters/toUri） | 纯参数拼装 | 无 | build 请求参数钳制 |
| github_query_builder.dart:GitHubQueryBuilder.escapeTerm/_quoteIfNeeded/_date/_range/_dateRange | 纯函数 | 无 | qualifier 拼装 |
| github_query_builder.dart:GitHubQueryBuilder.buildQuery/build | 纯函数 | 无 | OR 分组/qualifier/钳制 |
| github_query_builder.dart:TokenBucket（anonymousSearch/anonymousCore/authenticatedSearch/_refill/available/tryAcquire/waitTime/syncFromHeaders） | 纯限流原语；旧头注「只匿名不转发 Token」与现行登录预算口径冲突 | 只改注释：登录/匿名两档均用，authenticatedSearch 不再标「不启用」；逻辑无改 | 令牌桶与响应头校准 |
| github_query_builder.dart:RateLimitInfo.fromHeaders/exhausted | 纯解析 | 无 | 响应头校准 |
| github_query_builder.dart:SearchCancelledException/SearchCancelToken（cancel/onCancel/throwIfCancelled） | 纯逻辑，桌面取消（Esc/新查询）同样适用 | 无 | 取消令牌 |
| github_query_builder.dart:Debouncer.run/isCurrent/cancel/dispose | 纯逻辑；桌面输入防抖同样适用 | 无 | 防抖取代回调 |
| github_query_builder.dart:SerialExecutor.nextGeneration/isCurrent/enqueue | 纯逻辑 | 无 | 串行顺序 |
| github_query_builder.dart:SearchCache.get/etagOf/put/clear/length | 纯逻辑 LRU+TTL | 无 | 缓存淘汰/ETag |

## lib/search/concept_dictionary.dart → engine/search/concept_dictionary.dart（词典数据迁入，已登记）

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| concept_dictionary.dart:SearchConcept/searchConcepts（46 概念×10 语种词表数据） | 母语搜外语应用地基，平台无关；但含 3 处安卓残留 | launcher 删 topic `android-launcher`；game 删 `android-game`；app store 关键词 `fdroid client`→`software store`、删 topic `fdroid`（F-Droid 是安卓商店） | 词典数据无安卓残留 topic/关键词（全表扫描断言） |
| concept_dictionary.dart:foldDiacritics | 纯函数 | 无 | Café→cafe |
| concept_dictionary.dart:conceptExpansion | 纯函数（带单查询缓存） | 无 | 母语命中概念 |
| concept_dictionary.dart:multilingualExpansion | 纯函数 | 无（随词表自动去安卓词） | 多语种扩展上限14 |

## lib/engine/search_logic.dart → engine/search/search_logic.dart

通用改动：`Repo`→`SearchRepo`；去 `l10n.dart`/`models.dart`/
`translation_expander.dart` 导入；`isFork/archived == true` 改布尔直用。

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| search_logic.dart:normalizeQuery/compactQuery | 纯函数 | 无 | normalize/compact |
| search_logic.dart:developerOwners/developerProducts/developerRepoFullNames/isDeveloperRepo/isWhitelistQuery/whitelistPinScore | 开发者白名单是产品身份口径非平台假设；旗下产品含安卓工具（troot/airadb）但 Windows 版同样展示开发者旗下，保留 | 无（仅类型换 SearchRepo） | 白名单只认旗下产品全名 |
| search_logic.dart:queryExpansionTerms | 依赖未迁的 TranslationExpander | 改概念词典 + extraTerms 注入（见新写行） | 概念词典+注入 |
| search_logic.dart:editDistance | 纯函数 | 无 | kitten/sitting=3 |
| search_logic.dart:popularityScore | 有界星标分纯函数 | 无（注：旧注释「100星约14」实际公式为 15，测试按实际钉） | 有界对数 |
| search_logic.dart:fuzzyScore | 含安卓残留：hasAndroidInstaller+15、android topic+10、desktop/windows/macos/linux 降权（安卓商店口径） | 换 Windows 口径：hasWindowsInstaller+15、windows topic+10；降权改为 android/ios/iphone/ipad/macos/linux（查该平台不降），desktop/windows 不再降权 | windows 信号加分/其他平台降权/查该平台不降/中文类别词高星浮起 |
| search_logic.dart:fuzzyRank | 纯排序 | 无 | 精确名压倒/错一字母 |
| search_logic.dart:SearchSort（枚举） | 纯枚举 | 保留 | applySearchView 排序 |
| search_logic.dart:SearchSortLabel（extension） | 依赖 l10n tr()，属 UI 文案层 | **删，不迁**；文案归 UI/l10n 层 | — |
| search_logic.dart:descContains/strictMatch | 纯判定（经 queryExpansionTerms） | 无 | strictMatch 与 descContains |
| search_logic.dart:applySearchView | onlyAndroidInstaller 安卓筛选口径 | 改名 onlyWindowsInstaller，语义换已确认 Windows 包、核实中不放行；其余筛选/排序/白名单跨排序无改 | 仅 Windows 包筛选/语言/星标/最近更新/排序 |
| search_logic.dart:phoneticFold/isKeyboardNeighbor | 纯函数；QWERTY 邻键桌面键盘同样适用 | 无 | phoneticFold/邻键 |
| search_logic.dart:typoRecallQueries | 纯函数 | 无 | 召回路≤7/短词空 |
| search_logic.dart:typoSuggestion | 词表含安卓词 termux/magisk/android 且依赖 TranslationExpander.dictionaryTerms | 词表换概念词典英文词拆词 + 旗下产品 + github/windows/flutter/gitapps | githb→github |
| search_logic.dart:HotSearchKind/HotSearchTerm/aggregateHotSearchTerms | 纯聚合；_genericHotTopics 只挡安卓泛化词 | 泛化表补 windows/windows-app/win32/desktop/desktop-app/pc 等（安卓泛化词保留防污染热门） | 热门剔除平台泛化主题 |
| search_logic.dart:SearchScene/topicSceneQueries/relatedSceneQueries | 纯查询构建 | 无 | 场景查询 |
| search_logic.dart:relatedScore/relatedRank/topicRank | hasAndroidInstaller 加权；pushedAt 旧为字符串需 parse | 换 hasWindowsInstaller；pushedAt 改 DateTime? 直用 | 相关排序/种子排除 |
| search_logic.dart:searchBudgetPerMinute/searchRouteLimit/selectSearchRoutes | 纯配额函数，登录/匿名口径平台无关 | 无 | 预算与路数 |
| search_logic.dart:searchFirstBatchSize/searchContinuationBatchSize/searchContinuationPage/searchApiPageVariant/searchContinuationTotal/searchPoolTooSmall/searchShouldAutoFill/searchContinuationHasMore | 纯续载函数；注释含安卓池/仅安卓包表述 | 只改注释为 Windows/单平台表述，逻辑无改 | 续载分页/变体/哨兵/判定 |
| search_logic.dart:rrfFuse | 去重保 hasAndroidInstaller 一份、已确认安卓包强加分 | 换 hasWindowsInstaller 同位置同权重 | RRF 融合去重保已确认包 |
| search_logic.dart:ensureConfirmedInPool | 保已确认安卓包条目 | 换 Windows 包，逻辑无改 | 首屏池保确认条目 |
| search_logic.dart:installerVerifyPriority | 安卓信号：name/desc/topic 含 android/apk、Kotlin/Java/Dart 语言加分 | 改写 Windows 信号：windows/win32/win64/msix/msi、topic desktop、desc .exe、C#/F#/C++ 语言加分；权重档位不变 | 认 Windows 信号不认安卓信号（安卓仓得 0） |
| search_logic.dart:webSearchQueries | 纯查询构建 | 无 | 网页多路查询 |
| search_logic.dart:parseGitHubWebSearchRepos | 纯解析但构造旧 Repo | 改构造 SearchRepo（ownerLogin→owner），解析形态无改 | 嵌入 JSON/锚点两种形态 |

## 本批不迁（未审完/依赖未迁，登记待下批）

| 来源文件:函数 | 审阅结论 | 改动 | 测试 |
|---|---|---|---|
| lib/search/translation_expander.dart:全部（OnlineTranslator/TranslationSearchConfig/ExpandedQuery/TranslationExpander/词典数据） | 含在线翻译接口与安卓词条（电视→android tv、手机→android、软件→android app 等多处）；须逐词条审 Windows 口径后再迁 | 未进新工程；queryExpansionTerms 已留 extraTerms 注入点 | — |
| lib/search/search_pipeline.dart:全部（SearchDocument/TextNormalizer/LocalIndex/SearchHit/RemoteSearcher/RemoteSearchPage/SearchResultPage/bucketCompare/SearchPipeline） | 本地倒排/BM25 本身纯逻辑，但组装依赖 TranslationExpander，且与 search_logic 的 rrfFuse/fuzzyScore 两套排序并存，须先定 Windows 版用哪套再迁，避免双排序漂移 | 未进新工程，下批定版后逐函数审 | — |
| lib/engine/search_logic.dart:SearchSortLabel | 见上，UI 文案层 | 删，不迁 | — |

## 验证

- `flutter analyze lib/engine/search test/search_rewrite_test.dart`：No issues found。
- `flutter test test/search_rewrite_test.dart`：29 项全过。
- 未碰 main.dart/其他域文件；未发布。

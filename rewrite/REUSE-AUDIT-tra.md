# 复用逐函数审阅台账 · 翻译/推荐/登录（tra）

来源：`../lib/engine/translate.dart`（2790 行）、`recommendation_v2.dart`
（5880 行）、`github_auth.dart`（2512 行）。判据：是否适合 Windows 桌面；
不适合改写或删，未审不迁。本批只迁纯逻辑到
`lib/engine/translate_recommend_auth/`，网络/UI/状态机不迁。
测试：`test/tra_rewrite_test.dart`。

## 翻译 translate.dart → translate_logic.dart

| 来源函数 | 结论 | 改动 |
|---|---|---|
| resolveTranslateTarget / translateTargetOptions | 迁 | 去 l10n tr()，auto 标签归 UI；显式>界面>系统>英文口径不变 |
| default/observation/dead/allTranslateEngines、deadTranslateEndpoints、legacyDefaultTranslateOrders、isLegacyDefaultTranslateOrder | 迁 | 死线（有道/微软）仍移出默认链 |
| recommendedTranslateEngineOrder / isDefaultTranslateOrder / resolveTranslateEngines | 迁 | 按目标特调、手动顺序尊重、去重补齐关停过滤不变 |
| orderTranslateEnginesForAutoSwitch | 迁 | 上次成功/测速/冷却排序不变 |
| Translator._cachePut/_cacheGet/cachedSegment/rememberSegment（缓存键 `target\0trimmed`、上限 2000、空/原文不缓存） | 改写迁 | 抽为 translateCacheKey + TranslateCache LRU；凭据形态永不生成键（旧版 cachedSegment 同口径，put 侧补齐） |
| isMostlyChinese / isMostlyTarget / detectSourceLanguage | 迁 | 拉丁语种不误判口径不变 |
| chunkText | 迁 | 不变 |
| TranslateActivity / TranslateButtonState / resolveTranslateButtonState | 迁 | 不变（桌面按钮同三状态） |
| TranslateNodeHealth(+record/toJson/fromJson) / translateNodeScore / translateCircuitCooldown / pickTranslateNode | 迁 | EWMA/观察罚分/90s→900s 熔断不变 |
| translateEngineFailureKind | 改写迁 | 返回 TranslateFailureKind 枚举，文案归 UI 本地化 |
| TranslateException/TranslateCancelledException/CredentialTextException | 改写迁 | 去 tr()，异常不携带原文不变 |
| looksLikeCredentialText / maskSensitiveForUrlQuery / restoreMaskedSensitive | 迁 | 凭据形态拦截与 URL 掩码不变 |
| readTranslateResponseCapped / TranslateCancelToken | 迁 | 纯逻辑，网络层后续调用 |
| TranslateResult | 迁 | 不变 |
| translateEngineLabels / translateEngineNotes | 删（本域） | 纯展示文案，归 UI/l10n 域重写，不进纯逻辑 |
| Translator 全类其余：activityFor/requestCardRetry/_activity*/_orderedEngines/warmUp/_probeNode/_preProbe/_acquire/_release/exportNodeHealth/restoreNodeHealth/_recordNode/restoreLatencyMs/probeEngineSpeeds/_runners/configure/pretranslate/translate/_forgetEntry/_translateQueued/_enqueueBatch/_flushBatch/_runBatch/_translateNow/toChinese/translateForSearch/_openRequest/_sendCapped/_awaitShared/_getJson/_post 及各引擎 _lingva/_ai/testAiConnection/_aiRequest/_bingSession/_bing/_youdao/_microsoftToken/_microsoft/_google/_mozhi/_simply/_nodeLang/_volcano/_transmart/_extractNodeText/_myMemory、_TranslateEntry/_BatchItem | 未迁 | 网络引擎与队列状态机，未逐函数审完不迁；后续翻译网络域按本域链序/健康/缓存接口接入，AI 自定义引擎密钥须走 DPAPI 接口不得明文配置 |

## 推荐 recommendation_v2.dart → recommend_logic.dart

| 来源函数 | 结论 | 改动 |
|---|---|---|
| RecoEventType / RecoProfile.signalReliability | 改写迁 | RecoSignal 枚举；deleteInstaller→deleteDownloadedInstaller；usage 只认应用内自记，不读系统使用情况（删安卓权限假设） |
| applyEvent 各信号分支数值（star4/downloadComplete2.5/install6或补3.5/cardDwell0.3·0.8/detailDwell1·2 等）+ _creditDownload/_applyInstall/_applySkip 判定 | 改写迁 | 抽 signalBaseScore 纯函数（停留/位置/批量/帮别人/取消次数参数化）；画像账本副作用不迁 |
| 下载→星标强信号口径 | 迁 | downloadThenStarScore=6.5 为最强一档，测试锁定 |
| _applyUninstall 惩罚分档 | 改写迁 | 抽 uninstallPenalty（秒卸8/长期4/回滚批量小分/换代类别不罚） |
| usageScore / positionBiasFactor / _dwellFactor | 迁 | 不变 |
| _effective/_combined/marginalDecay(0.6) | 改写迁 | decayedWeight/combinedWeight/marginalFactor 纯函数，负分半衰期封顶 30 天不变 |
| qualityScore / freshnessScore / isFreshRelease / _installableScore | 改写迁 | hasAndroidInstaller→hasWindowsInstaller（Windows 包认领），其余权重不变 |
| RecoConfig 多目标权重 wRelevance.40/wQuality.25/wFreshness.10/wInstallable.10/wExplore.10/wComplement.05、satisfactionSuppression.85 | 改写迁 | candidateScore 纯函数含满足压制 |
| RecoProfile.exploreRatio（冷40/普通30/成熟25/目的10/下限15） | 改写迁 | exploreRatio 纯参数版（新用户/强事件计数由调用方判） |
| _rerank 的 mmrValue/quotaOk/多样性下限/熵守卫/探索落位 | 改写迁 | mmrValue/diversityGuard/rerankDiverse：窗口同类≤3、不连续3同类、前20同作者≤2、探索质量门槛0.35；同类相似度简化为类别相等（完整话题相似度待画像域） |
| RecoConfig 其余参数、RecoCategoryState/RecoStateParams/RecoSessionContext/RecoItemRelation/RecoUserFeatures/RecoDeviceContext/RecoRecallSource/RecoCandidate/RecoNotInterestedReason/RecoMetrics/RecoSession/RecoCategoryUserType/RecoDesign*/RecoItemKind/RecoRelationKind/RecoUsageKind/RecoItem、normalizeCategoryKey/categoryKeysOf/primaryCategoryOf/secondaryCategoriesOf/majorCategoryOf/categoryZhName/tagConfidenceOf/inferCategories/tagCredibilityOf/tagIdf/computeTagIdf/categorySimilarity、Evidence*/fuseCategoryEvidence、RepoSnapshot/GrowthAssessment/snapshotGrowth/maintenanceHealthScore/categoryPercentile/dataFreshnessConfidence、extractDesignFeatures、isSameCategory、RecoEvent/RecoSurface、InstalledState/LongTermUseAssessment/RecoGuardMetrics | 未迁 | 依赖 tag_taxonomy 与画像账本，未逐函数审完不迁；其中 requiresRoot/requiresGms/mobileLargePackageBytes/RecoNetworkType.mobile 等安卓假设后续迁入时删，hasAndroidInstaller 一律改 Windows 包口径 |
| RecoProfile 全类其余：factorFor、markExposed/isExposed/merge、blockDesignValue/designBonusFor/_learnDesign、refreshTaste/tasteRefreshActive、recordRecommendationExposure、categoryInCooldown、noveltyScore、impressionCount30、categorySampleCount/categoryConfidence/shrinkCoefficient/categoryWindowScores/personalDownloadBaseline30/normalizedProfessionalScore、isSensitiveCategory、attributeWeight/attributesOf（含 root/gms 属性删）、deleteCategory、seedFrom*、setManualCategoryType、item/category/author/languageWeight、_add/_applyBase/_batchFactor、_installedSatisfaction/satisfactionFor/_isSatisfiedCategory、_acts、professionalScore*、categoryUserTypes、topInterestTags、isSensitiveItem、impressionCount、applyEvent 本体、checkPendingRestores、clearSessionSearch/clearAll、loadMap/toMap、longTermAssessment、usageKindOf（launcher/ime 等安卓类别后续改写） | 未迁 | 状态机与持久化，未审不迁；信号数值已抽纯函数先行锁定 |
| rankRecommendations/_tanh/ScoredReco、RecallSourceStats/RecallDiagnostics、RecoFeedbackKind/FeedbackSample/EvaluationFilterResult/RecoEventLedger、NearDuplicateResult、RecoCostPreferences/CostAssessment、RecoScoreBand/Calibration*、RecoTrust*/TrustAssessment、RecoLifecycle/LifecycleAssessment、RecoScoreGroups/GroupedScore、rankCandidates/recordCandidates/exposureShare/warnings/feedbackMaturity、resolveIdentity/registerIdentityAlias、itemSimilarityV22/mmrRerankV22/sizeCost/categoryUncertaintyBonus/explorationBonusFor/nextStepRecommendations/applyV22Adjustments | 未迁 | 全量排序/信任/生命周期/v2.2 增量层未逐函数审完不迁，不冒充已迁 |

## 登录 github_auth.dart → auth_logic.dart + credential_vault.dart

| 来源函数 | 结论 | 改动 |
|---|---|---|
| GithubCredential（expiringSoonAt/fromOAuthJson/encode/decode） | 改写迁 | 时钟注入 nowMs；encode→encodeForVault/decodeFromVault，产物只能交 DPAPI 加密，严禁明文落盘；新增 expiredAt/refreshExpiredAt；toString 不泄漏 token |
| shouldRefreshCredential / mergeRefreshedCredential / refreshErrorNeedsRelogin | 改写迁 | 口径不变，补 refresh 本身过期不再刷（刷必失败走重登） |
| redirectHeaderPolicy | 迁 | 跨 host 剥 Authorization 不变 |
| deviceFlowPollChannelOrder/nextDeviceFlowPollChannel/deviceFlowSlowDownInterval/deviceFlowFailureBackoffInterval/deviceFlowPollWait/isValidDeviceFlowResponse | 改写迁 | 删加速线路通道（route）：Windows 直连优先、doh 备用，device_code 不发第三方线路；旧 route 入参回落直连序 |
| safeGithubVerificationUri/buildGithubVerificationUrl/githubDeviceVerificationPath/githubVerificationUrlMaxLength | 改写迁 | 白名单不变；build 去 verificationUri 形参（服务端地址一律不采信，旧版亦归一） |
| sanitizePatToken | 迁 | 不变 |
| githubTokenStorageKey/githubAccountAlreadyExists/dedupeGithubAccounts/upsertGithubAccount/parseGithubAccounts | 改写迁 | GithubUser→GithubAccountRef（只判身份）；parseGithubAccountIndex 只读 login，完整资料归数据域 |
| GithubAuthException、authPost/authApi 上限常量 | 迁 | dohMaxBodyBytes 随 DoH 未迁删 |
| Android Keystore secureStore 假设 | 改写删 | 改 credential_vault.dart 接口，platform 层用 DPAPI（CryptProtectData 当前用户）或 Credential Manager 实现，本域无存储实现、无明文密钥逻辑 |
| GithubUser.fromJson/toJson（含 normalizeGithubAvatarUrl） | 未迁 | 公开资料解析归数据域，未审不迁 |
| DeviceFlowSession（含 pollRoute/AccelRoute） | 未迁 | 会话状态随网络域重写，pollRoute 加速线路口径删 |
| readCappedBody、_isValidIpv4/_isValidIpv6/parseDohAnswers/parseDohShortAnswers/dohEndpointsForHost/dohRecordTypeForHost、qrCodeLayout | 未迁 | DoH 备用解析与二维码排版未审不迁；Windows 先走系统解析，接入 DoH 须另审 |
| GithubAuth 全类：cancelPolling/_loginClient/_closeLoginClient/verificationUrl/_invalidateStaleAuthRoutes/_validatedAuthRouteUsed/_resolveDoh/_resolveDohOnce/_dohClient/_postFormDoh/startDeviceFlow/_safeVerificationUri*/pollCredential/pollToken/refreshCredential/_pickAuthApiRoute*/_apiOnce/debugApiOnceForTest/_apiDirect/_apiRequest/_api/_errorHint/_starPath/_fetchPublicProfileHtml/fetchUser/star/unstar/isStarred、scopeDescription 等 | 未迁 | 网络实现未逐函数审完不迁；后续登录网络域只许直连 github.com/api.github.com、授权页官方地址、凭据经 CredentialVault 存取 |

// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 预加载六档与液态玻璃分层（beta26 重新分级，纯逻辑可单测）。
///
/// 预加载：关闭 / 省流 / 均衡（默认）/ 极速 / 超速 / 全速，替代旧「开关+页数」。
/// 旧设置迁移：关→关闭，开+1 页→均衡，开+2/3 页→极速（省流为
/// 新档，无旧值映射进来）。默认均衡保证大陆弱网可用：首屏旧
/// 缓存先出、预取有界低优先级；自动降级（计费/弱网/下载中/
/// 登录中）只降预取，绝不影响用户主动操作。
///
/// 玻璃：先按表面分层再按档开——L0 内容层（卡片面）仅 G3，
/// L1 悬浮层 G1 起，L2 独立控件 G2 起，L3 装饰重复件永不玻璃。
/// 旧 0/1/2/3 → G0 关闭（真关）/ G1 轻盈（默认）/ G2 浓郁 /
/// G3 全局实验，数值不变、语义换新（glassSchema=2 标记）。
library;

/// 预加载档位值（持久化 int，勿改序）。
const preloadTierOff = 0;
const preloadTierSaver = 1;
const preloadTierBalanced = 2;
const preloadTierTurbo = 3;
const preloadTierUltra = 4;
const preloadTierMax = 5;
const preloadTierCount = 6;

/// 玻璃档位值（持久化 int，旧值同序迁移，勿改序）。
const glassTierOff = 0;
const glassTierLight = 1;
const glassTierRich = 2;
const glassTierGlobal = 3;

/// G3 一屏内容层 pane 上限（护栏：超限的卡片按序退实色）。
const glassContentPaneCap = 12;

/// 旧「开关+页数」→ 预加载六档（纯逻辑可单测）。
int migratePreloadTier({required bool enabled, required int pages}) {
  if (!enabled) return preloadTierOff;
  return pages.clamp(1, 3) >= 2 ? preloadTierTurbo : preloadTierBalanced;
}

/// 预加载档位 → 旧版可读的开关/页数（备份双向兼容：新备份
/// 导入旧版时旧版读这两个字段，不崩且行为接近；省流在旧版
/// 近似为开+1 页，关闭为关）。
({bool enabled, int pages}) legacyPreloadOf(int tier) => switch (tier) {
  preloadTierOff => (enabled: false, pages: 1),
  >= preloadTierTurbo => (enabled: true, pages: 3),
  _ => (enabled: true, pages: 1),
};

/// 旧四档最高档（极速=3）升级映射：选过最高档的用户
/// 升级后仍最高（全速=5）；新存档带 preloadSchema=2，
/// 新选的极速不再被映射。
int migratePreloadTierV2(int tier, {required int schema}) =>
    schema < 2 && tier == preloadTierTurbo ? preloadTierMax : tier.clamp(0, 5);

/// 一档预加载的具体预算。全部有界：页数/分类数/头像张数/
/// 头像并发/网页预热页数都有上限，任何档都不无界预取。
class PreloadPlan {
  const PreloadPlan({
    required this.tier,
    required this.pages,
    required this.categories,
    required this.avatarLimit,
    required this.avatarConcurrency,
    required this.webPages,
    required this.startupProbe,
    required this.translateProbeAtStartup,
    required this.pretranslateCards,
  });

  /// 生效档位（自动降级后）。
  final int tier;

  /// 发现/搜索后续页预取页数。
  final int pages;

  /// 相邻分类预取个数（极速档 4=全部其他分类）。
  final int categories;

  /// 头像预热张数上限（共享连接池）。
  final int avatarLimit;

  /// 头像预热并发上限。
  final int avatarConcurrency;

  /// 网页整页预热页数：0 不预热，2 只登录+设备码，
  /// 99 常用位置全量（仅极速档，仍受原生白名单/节流封顶）。
  final int webPages;

  /// 启动后台测速（加速/镜像）：省流/关闭不测，用上次结果。
  final bool startupProbe;

  /// 启动翻译测速：仅均衡/极速且延后到空闲；省流/关闭不测，
  /// 用户进翻译设置/实际翻译时走现有通道。
  final bool translateProbeAtStartup;

  /// 预翻译条数：量给足（发现/搜索/详情预取/推荐卡简介与
  /// 理由全提前翻），随档位放大、慢网降档，低优先队列执行。
  final int pretranslateCards;

  bool get enabled => tier != preloadTierOff;
}

/// 档位预算表（纯逻辑可单测）。
PreloadPlan preloadPlanForTier(int tier) => switch (tier.clamp(0, 5)) {
  preloadTierSaver => const PreloadPlan(
    tier: preloadTierSaver,
    pages: 1,
    categories: 0,
    avatarLimit: 12,
    avatarConcurrency: 2,
    webPages: 0,
    startupProbe: false,
    translateProbeAtStartup: false,
    pretranslateCards: 24,
  ),
  preloadTierBalanced => const PreloadPlan(
    tier: preloadTierBalanced,
    pages: 1,
    categories: 1,
    avatarLimit: 24,
    avatarConcurrency: 4,
    webPages: 2,
    startupProbe: true,
    translateProbeAtStartup: true,
    pretranslateCards: 96,
  ),
  preloadTierTurbo => const PreloadPlan(
    tier: preloadTierTurbo,
    pages: 3,
    categories: 4,
    avatarLimit: 48,
    avatarConcurrency: 6,
    webPages: 99,
    startupProbe: true,
    translateProbeAtStartup: true,
    pretranslateCards: 288,
  ),
  preloadTierUltra => const PreloadPlan(
    tier: preloadTierUltra,
    pages: 6,
    categories: 4,
    avatarLimit: 96,
    avatarConcurrency: 8,
    webPages: 99,
    startupProbe: true,
    translateProbeAtStartup: true,
    pretranslateCards: 576,
  ),
  preloadTierMax => const PreloadPlan(
    tier: preloadTierMax,
    pages: 12,
    categories: 4,
    avatarLimit: 192,
    avatarConcurrency: 12,
    webPages: 99,
    startupProbe: true,
    translateProbeAtStartup: true,
    pretranslateCards: 1152,
  ),
  _ => const PreloadPlan(
    tier: preloadTierOff,
    pages: 0,
    categories: 0,
    avatarLimit: 0,
    avatarConcurrency: 0,
    webPages: 0,
    startupProbe: false,
    translateProbeAtStartup: false,
    pretranslateCards: 0,
  ),
};

/// 自动降级后的生效计划（纯逻辑可单测）：
/// - 下载进行中 / 登录暂停门持有：预取全停（带宽让给用户
///   正在做的事），恢复后按原档继续；
/// - 计费/弱网：临时降一档（省流再降即停预取），网络恢复
///   后自动回升；降级只影响预取，不影响主动加载。
PreloadPlan effectivePreloadPlan(
  int tier, {
  bool meteredOrWeak = false,
  bool downloading = false,
  bool backgroundPaused = false,
}) {
  if (downloading || backgroundPaused) {
    return preloadPlanForTier(preloadTierOff);
  }
  final t = tier.clamp(0, 5);
  return preloadPlanForTier(meteredOrWeak && t > 0 ? t - 1 : t);
}

/// 玻璃表面分层：浮在内容上的才玻璃，内容本身不玻璃，
/// 一面一 pane，重复出现的件不玻璃。
enum GlassLayer {
  /// L0 内容层：卡片面/信息卡/板块卡。仅 G3 全局实验档玻璃，
  /// 且受一屏 pane 上限与滚动冻结护栏约束。
  content,

  /// L1 悬浮层：Dock/返回钮/独立搜索圆钮/浏览器底栏整栏/
  /// 地址胶囊。G1 起玻璃，整面一 pane、内件不再套。
  floating,

  /// L2 独立控件：主 CTA/菜单胶囊/可点 chip/顶栏胶囊钮。
  /// G2 起玻璃。
  control,

  /// L3 装饰重复件：MetaChip/行内图标圆/统计格/头像占位。
  /// 永不玻璃（旧全局档逐行 pane 行为废除）。
  decorative,
}

/// 档位×分层判定（纯逻辑可单测；嵌套抑制与 pane 上限在
/// UI 层 GlassTierScope 叠加，本函数只答档位资格）。
bool glassLayerEnabled(int tier, GlassLayer layer) => switch (layer) {
  GlassLayer.floating => tier >= glassTierLight,
  GlassLayer.control => tier >= glassTierRich,
  GlassLayer.content => tier >= glassTierGlobal,
  GlassLayer.decorative => false,
};

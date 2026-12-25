// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 支持开发者（自愿赞助外链）：按捐赠合规指南，只做关于页普通
/// 条目 + 半屏说明 + 系统浏览器外跳；不内嵌支付、不在软件内
/// 收款、不与任何功能/权益挂钩、不弹窗诱导。
library;

/// 爱发电创作者主页链接（硬编码，防远程配置劫持换链）。
///
/// lhj 本人爱发电主页（2026-12-24 提供），并同步仓库
/// .github/FUNDING.yml 与 README「支持开发」小节，三处一致。
/// 链接为空或域名不在白名单时，关于页不显示支持入口，
/// 不做点了没用的假入口，也不猜链接（猜错会把钱付给他人）。
const String afdianSupportUrl = 'https://afdian.com/a/lhjyxy99';

/// 商店渠道开关：Google Play 等商店构建用
/// --dart-define=GITAPPS_STORE_BUILD=true 构建时隐藏外链
/// 赞助入口（商店付款政策与外链打赏冲突，二选一不混）。
const bool isStoreBuild = bool.fromEnvironment('GITAPPS_STORE_BUILD');

/// 爱发电域名白名单：只放行 https + 官方域名，拒绝仿冒站。
bool isValidAfdianUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return (host == 'afdian.com' ||
          host == 'www.afdian.com' ||
          host == 'afdian.net' ||
          host == 'www.afdian.net') &&
      uri.pathSegments.any((segment) => segment.isNotEmpty);
}

/// 关于页「支持开发者」入口是否显示：链接真填好且非商店版才显示。
bool get supportEntryVisible =>
    !isStoreBuild && isValidAfdianUrl(afdianSupportUrl);

/// 赞助名单条目：只记录经赞助者同意公开的昵称与累计金额（元），
/// 金额仅用于名单排序展示，不与任何功能/权益挂钩。
class SponsorEntry {
  const SponsorEntry({required this.name, required this.amountYuan});
  final String name;
  final double amountYuan;
}

/// 赞助名单（手动静态维护）：爱发电 query-sponsor 需创作者
/// user_id + API Token 签名，Token 不能内置进 IPA（可被提取
/// 冒用），公开主页也无赞助者名单接口，故不联网拉取、不造假
/// 名单；有赞助后由 lhj 核对同意公开的昵称再随版本更新此表。
/// 当前尚无人赞助，为空表，界面走「暂无赞助者」空状态。
const List<SponsorEntry> sponsorEntries = <SponsorEntry>[];

/// 名单按赞助金额从高到低排序；金额相同保持录入先后，
/// 空昵称/非正金额的坏条目直接剔除，不占名次。
List<SponsorEntry> sortedSponsors([
  List<SponsorEntry> entries = sponsorEntries,
]) {
  final valid = <(int, SponsorEntry)>[
    for (var i = 0; i < entries.length; i++)
      if (entries[i].name.trim().isNotEmpty &&
          entries[i].amountYuan.isFinite &&
          entries[i].amountYuan > 0)
        (i, entries[i]),
  ];
  valid.sort((a, b) {
    final byAmount = b.$2.amountYuan.compareTo(a.$2.amountYuan);
    return byAmount != 0 ? byAmount : a.$1.compareTo(b.$1);
  });
  return [for (final e in valid) e.$2];
}

/// 金额展示：整数不带小数，非整数保留两位并去掉末尾零。
String formatSponsorAmount(double amountYuan) {
  var text = amountYuan.toStringAsFixed(2);
  if (text.contains('.')) {
    text = text
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }
  return '¥$text';
}

// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置 GitHub 镜像目录（下载 + 搜索共用优先级）。
/// 来源：后端 mirrors/list 探活、XIU2/UserScript 公益加速源清单、
/// gh-proxy 官方节点与近期公开实测清单交叉整理（2026-12-24）。
/// 150 条内置镜像全部默认开启（用户 2026-12-27 定版；
/// 含初始 14 条）。启动只测 Top、其余懒测不抢带宽，
/// 观察/死线探活门控不参与选线，用户可在设置关闭。
/// 只代理公开 URL，绝不带 Token/账号（见 api.dart 红线）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'github_preload.dart' show backgroundWorkPaused;
import 'l10n.dart';

import 'models.dart';
import 'perf.dart';

/// 内置镜像目录缓存：旧 getter 每访问重建 151 个 Mirror
/// （含 tr 本地化），resolveMirrors 逐 id 调 mirrorById
/// 即 O(n²) 构造（约 2.3 万/轮）。现按语言版本缓存单例：
/// region/note 随界面语种与运行时译文变化，故缓存键 =
/// L10n.effective + L10n.revision（切语言/译文批量到达
/// 时 revision 递增自动重建），语义与旧 getter 一致。
/// 返回不可变列表，调用方不得原地增删（旧代码均只读/
/// 拷贝后排序，审计已核）。
List<Mirror>? _builtinMirrorsCache;
String _builtinMirrorsCacheKey = '';

List<Mirror> get builtinMirrors {
  final key = '${L10n.effective}|${L10n.revision.value}';
  final cached = _builtinMirrorsCache;
  if (cached != null && _builtinMirrorsCacheKey == key) return cached;
  final built = List<Mirror>.unmodifiable(_buildBuiltinMirrors());
  _builtinMirrorsCache = built;
  _builtinMirrorsCacheKey = key;
  _builtinMirrorByIdCache = {for (final m in built) m.id: m};
  _builtinMirrorTemplatesCache = {for (final m in built) m.urlTemplate};
  return built;
}

/// 内置镜像 id → Mirror 索引（与 [builtinMirrors] 同缓存
/// 世代，O(1) 查；mirrorById/resolveMirrors 不再线性扫
/// + 逐次重建目录）。
Map<String, Mirror> _builtinMirrorByIdCache = const {};
Map<String, Mirror> get builtinMirrorById {
  builtinMirrors; // 触发按语言版本刷新缓存世代
  return _builtinMirrorByIdCache;
}

/// 内置镜像模板集（判「是否内置模板」O(1)，替代 any 线性扫）。
Set<String> _builtinMirrorTemplatesCache = const {};
Set<String> get builtinMirrorTemplates {
  builtinMirrors;
  return _builtinMirrorTemplatesCache;
}

List<Mirror> _buildBuiltinMirrors() => <Mirror>[
  Mirror(
    id: 'edgeone_gh_proxy_org',
    name: 'edgeone.gh-proxy.org',
    urlTemplate: 'https://edgeone.gh-proxy.org/{url}',
    region: tr('全球 EdgeOne', 'Global EdgeOne'),
    note: tr(
      '中国大陆适配较好；发布版/原始文件/接口 均可尝试，近期实测靠前',
      'Mainland China adapts well; you can try Release/raw files/API, and the recent actual test is the best.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_org',
    name: 'gh-proxy.org',
    urlTemplate: 'https://gh-proxy.org/{url}',
    region: tr('美国 / Cloudflare', 'United States / Cloudflare'),
    note: tr(
      '主力镜像；发布版/原始文件/接口，全球可用',
      'Main image; Release/raw files/API, available globally',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hk_gh_proxy_org',
    name: 'hk.gh-proxy.org',
    urlTemplate: 'https://hk.gh-proxy.org/{url}',
    region: tr('中国香港', 'Hong Kong, China'),
    note: tr(
      '香港节点；亚洲下载快，Raw 有约 2 小时缓存',
      'Hong Kong node; fast downloading in Asia, Raw has about 2 hours of cache',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cdn_gh_proxy_org',
    name: 'cdn.gh-proxy.org',
    urlTemplate: 'https://cdn.gh-proxy.org/{url}',
    region: tr('全球 Fastly CDN', 'Global Fastly CDN'),
    note: tr(
      'CDN 分流备用；主域抖动时切换',
      'CDN offload backup; switch when primary domain jitters',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'v6_gh_proxy_org',
    name: 'v6.gh-proxy.org',
    urlTemplate: 'https://v6.gh-proxy.org/{url}',
    region: tr('全球 IPv6', 'Global IPv6'),
    note: tr(
      'IPv6 网络适配；无 IPv6 时可能失败',
      'IPv6 network adaptation; may fail without IPv6',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_com',
    name: 'gh-proxy.com',
    urlTemplate: 'https://gh-proxy.com/{url}',
    region: tr('韩国 / 全球', 'Korea / Global'),
    note: tr(
      '后端探活 ok；实测可代理 api.github.com 返回正常数据，接口单独启用',
      'Backend probe ok; verified to proxy api.github.com with 200 JSON, API enabled',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_vip',
    name: 'ghproxy.vip',
    urlTemplate: 'https://ghproxy.vip/{url}',
    region: tr('全球社区', 'Global community'),
    note: tr(
      'API 代理有公开用例；稳定性待真机观察',
      'API proxy has public use cases; stability needs to be observed on real machines',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_llkk_cc',
    name: 'gh.llkk.cc',
    urlTemplate: 'https://gh.llkk.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '曾实测较快，近期也有超时报告；失败自动切换',
      'It has been tested faster in the past, and there have been timeout reports recently; it automatically switches if it fails.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_net',
    name: 'ghproxy.net',
    urlTemplate: 'https://ghproxy.net/{url}',
    region: tr('法国 / 欧洲', 'France / Europe'),
    note: tr(
      '欧洲适配；发布版/原始文件 可用，速度波动较大',
      'European adaptation; Release/raw files available, speed fluctuations are large',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'wget_la',
    name: 'wget.la',
    urlTemplate: 'https://wget.la/{url}',
    region: tr('香港/台湾/日本/美国', 'Hong Kong/Taiwan/Japan/United States'),
    note: tr(
      '多地区 CDN 不固定；亚洲与美洲均可尝试',
      'Multi-region CDN is not fixed; you can try it in Asia and America',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'xsadwsd_kdns_fr',
    name: 'xsadwsd.kdns.fr',
    urlTemplate: 'https://xsadwsd.kdns.fr/{url}',
    region: tr('欧洲社区', 'European community'),
    note: tr('近期四项实测通过；发布版下载较快', 'Four recent tests passed; Release is faster'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'tvv_tw',
    name: 'tvv.tw',
    urlTemplate: 'https://tvv.tw/{url}',
    region: tr('中国台湾', 'Taiwan, China'),
    note: tr('台湾节点；近期实测通过', 'Taiwan node; recently tested and passed'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_imciel',
    name: 'ghproxy.imciel.com',
    urlTemplate: 'https://ghproxy.imciel.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '近期实测通过；地区随线路变化',
      'Passed the recent actual test; the area changes with the line',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'fastgit_cc',
    name: 'fastgit.cc',
    urlTemplate: 'https://fastgit.cc/{url}',
    region: tr('美国 / 全球', 'United States / Global'),
    note: tr(
      '近期有通过也有失效报告；作备用',
      'There have been recent pass and failure reports; for backup',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_ednovas',
    name: 'github.ednovas.xyz',
    urlTemplate: 'https://github.ednovas.xyz/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr(
      '近期实测通过，延迟可能偏高',
      'The recent actual test passed, the delay may be high',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_h233',
    name: 'gh.h233.eu.org',
    urlTemplate: 'https://gh.h233.eu.org/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr(
      '公益加速源；发布版/原始文件/搜索待实测',
      'Community acceleration source; Release/raw files/search to be tested',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hackclub_api',
    name: 'gh-proxy.hackclub.com',
    urlTemplate: 'https://gh-proxy.hackclub.com/gh/{apiPath}',
    region: tr('美国 Hack Club', 'American Hack Club'),
    note: tr(
      '仅 GitHub API/搜索专用，不下载安装包',
      'GitHub API/search only, no APK package download',
    ),
    supportsSearch: true,
    supportsDownload: false,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_ddlc',
    name: 'gh.ddlc.top',
    urlTemplate: 'https://gh.ddlc.top/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr(
      '公益源；曾出现 429 限流，默认关闭',
      'Community source; 429 current limit has occurred and is closed by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'dl_ghpig',
    name: 'dl.ghpig.top',
    urlTemplate: 'https://dl.ghpig.top/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('公益下载源；默认关闭', 'Community download source; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'slink_ltd',
    name: 'slink.ltd',
    urlTemplate: 'https://slink.ltd/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('公益加速源；默认关闭', 'Community acceleration source; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_net',
    name: 'gh-proxy.net',
    urlTemplate: 'https://gh-proxy.net/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_ygxz',
    name: 'gh-proxy.ygxz.in',
    urlTemplate: 'https://gh-proxy.ygxz.in/{url}',
    region: tr('印度域名社区', 'Indian Domain Name Community'),
    note: tr('地区未核实；默认关闭', 'Region not verified; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_idayer',
    name: 'gh.idayer.com',
    urlTemplate: 'https://gh.idayer.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('曾 429 限流；默认关闭', '429 current limit; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_1888866',
    name: 'ghproxy.1888866.xyz',
    urlTemplate: 'https://ghproxy.1888866.xyz/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_boki',
    name: 'github.boki.moe',
    urlTemplate: 'https://github.boki.moe/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cors_isteed',
    name: 'cors.isteed.cc',
    urlTemplate: 'https://cors.isteed.cc/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('CORS/下载代理；默认关闭', 'CORS/Download Proxy; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_it',
    name: 'ghproxy.it',
    urlTemplate: 'https://ghproxy.it/{url}',
    region: tr('美国洛杉矶', 'Los Angeles, United States'),
    note: tr(
      '意大利域名、节点在洛杉矶；默认关闭',
      'Italian domain name and node in Los Angeles; closed by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_jasonzeng',
    name: 'gh.jasonzeng.dev',
    urlTemplate: 'https://gh.jasonzeng.dev/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_monlor',
    name: 'gh.monlor.com',
    urlTemplate: 'https://gh.monlor.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_geekery',
    name: 'github.geekery.cn',
    urlTemplate: 'https://github.geekery.cn/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghfile_geekertao',
    name: 'ghfile.geekertao.top',
    urlTemplate: 'https://ghfile.geekertao.top/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('曾 429 限流；默认关闭', '429 current limit; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghp_keleyaa',
    name: 'ghp.keleyaa.com',
    urlTemplate: 'https://ghp.keleyaa.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_chjina',
    name: 'gh.chjina.com',
    urlTemplate: 'https://gh.chjina.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghpxy_hwinzniej',
    name: 'ghpxy.hwinzniej.top',
    urlTemplate: 'https://ghpxy.hwinzniej.top/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cdn_crashmc',
    name: 'cdn.crashmc.com',
    urlTemplate: 'https://cdn.crashmc.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'git_yylx',
    name: 'git.yylx.win',
    urlTemplate: 'https://git.yylx.win/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitproxy_mrhjx',
    name: 'gitproxy.mrhjx.cn',
    urlTemplate: 'https://gitproxy.mrhjx.cn/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_cxkpro',
    name: 'ghproxy.cxkpro.top',
    urlTemplate: 'https://ghproxy.cxkpro.top/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr(
      '曾实测较快；默认关闭',
      'It has been measured to be faster; it is turned off by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_xxooo',
    name: 'gh.xxooo.cf',
    urlTemplate: 'https://gh.xxooo.cf/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'down_npee',
    name: 'down.npee.cn',
    urlTemplate: 'https://down.npee.cn/?{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('查询串代理；默认关闭', 'Query string proxy; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'raw_ihtw',
    name: 'raw.ihtw.moe',
    urlTemplate: 'https://raw.ihtw.moe/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr(
      '曾实测较快；默认关闭',
      'It has been measured to be faster; it is turned off by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_zwy',
    name: 'gh.zwy.one',
    urlTemplate: 'https://gh.zwy.one/{url}',
    region: tr('美国洛杉矶', 'Los Angeles, United States'),
    note: tr('曾实测速度优秀；默认关闭', 'Excellent measured speed; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_monkeyray',
    name: 'ghproxy.monkeyray.net',
    urlTemplate: 'https://ghproxy.monkeyray.net/{url}',
    region: tr('美国洛杉矶', 'Los Angeles, United States'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_catmak',
    name: 'gh.catmak.name',
    urlTemplate: 'https://gh.catmak.name/{url}',
    region: tr('韩国首尔', 'Seoul, South Korea'),
    note: tr(
      'Raw 为主，下载/搜索待实测；默认关闭',
      'Raw is mainly used, downloading/searching is pending actual testing; it is turned off by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'g_blfrp',
    name: 'g.blfrp.cn',
    urlTemplate: 'https://g.blfrp.cn/{url}',
    region: tr('日本东京', 'Tokyo, Japan'),
    note: tr(
      'Raw 为主，下载/搜索待实测；默认关闭',
      'Raw is mainly used, downloading/searching is pending actual testing; it is turned off by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hub_glowp',
    name: 'hub.glowp.xyz',
    urlTemplate: 'https://hub.glowp.xyz/{url}',
    region: tr('中国香港', 'Hong Kong, China'),
    note: tr(
      '曾域名到期失效；保留备用默认关闭',
      'Once the domain name expires, it will become invalid; keep it as a backup and it will be closed by default.',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'githubfast',
    name: 'githubfast.com',
    urlTemplate: 'https://githubfast.com{path}',
    region: tr('韩国', 'South Korea'),
    note: tr(
      '整站镜像，仅下载尝试、不走搜索 API；默认关闭',
      'Full site mirror, only download attempts, no search API; closed by default',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'kkgithub',
    name: 'kkgithub.com',
    urlTemplate: 'https://kkgithub.com{path}',
    region: tr('香港/日本/新加坡', 'Hong Kong/Japan/Singapore'),
    note: tr(
      '整站镜像，仅下载尝试、不走搜索 API；默认关闭',
      'Full site mirror, only download attempts, no search API; closed by default',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'bgithub',
    name: 'bgithub.xyz',
    urlTemplate: 'https://bgithub.xyz{path}',
    region: tr('荷兰 / 欧洲', 'Netherlands / Europe'),
    note: tr(
      '整站镜像，有缓存；仅下载尝试，默认关闭',
      'Full site mirror, cached; only download attempt, closed by default',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitclone',
    name: 'gitclone.com',
    urlTemplate: 'https://gitclone.com/{urlWithoutScheme}',
    region: tr('中国国内', 'Domestic China'),
    note: tr(
      '国内缓存镜像，首次较慢；仅下载尝试，默认关闭',
      'Domestic cache mirroring, slow for the first time; only download attempt, closed by default',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hub_gitmirror',
    name: 'hub.gitmirror.com',
    urlTemplate: 'https://hub.gitmirror.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 复测已失效，降级观察默认关闭',
      'Dead in Dec 2026 retest; demoted to watch, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghfast_top',
    name: 'ghfast.top',
    urlTemplate: 'https://ghfast.top/{url}',
    region: tr(
      '日本/韩国/新加坡/美国/德国',
      'Japan/South Korea/Singapore/United States/Germany',
    ),
    note: tr(
      '多国 CDN；后端探活不可用，默认关闭',
      'Multi-national CDN; backend exploration down, closed by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'moeyy_xyz',
    name: 'github.moeyy.xyz',
    urlTemplate: 'https://github.moeyy.xyz/{url}',
    region: tr('新加坡/香港/日本', 'Singapore/Hong Kong/Japan'),
    note: tr('后端探活不可用；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghps_cc',
    name: 'ghps.cc',
    urlTemplate: 'https://ghps.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('后端探活不可用；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_99988866_xyz',
    name: 'gh.api.99988866.xyz',
    urlTemplate: 'https://gh.api.99988866.xyz/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('后端探活不可用；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'mirror_ghproxy',
    name: 'mirror.ghproxy.com',
    urlTemplate: 'https://mirror.ghproxy.com/{url}',
    region: tr('日本/韩国/德国', 'Japan/Korea/Germany'),
    note: tr(
      '老牌镜像，多次关停/超时报告；默认关闭',
      'Old mirror, multiple shutdown/timeout reports; disabled by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_com',
    name: 'ghproxy.com',
    urlTemplate: 'https://ghproxy.com/{url}',
    region: tr('韩国 / 全球', 'Korea / Global'),
    note: tr(
      '2026-12-26 复测已关停，降级观察默认关闭',
      'Shut down in Dec 2026 retest; demoted to watch, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_cc',
    name: 'ghproxy.cc',
    urlTemplate: 'https://ghproxy.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '近期解析失效报告；默认关闭',
      'Recent parsing failure reports; turned off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghp_ci',
    name: 'ghp.ci',
    urlTemplate: 'https://ghp.ci/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '近期解析失效报告；默认关闭',
      'Recent parsing failure reports; turned off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hub_fastgit',
    name: 'hub.fastgit.org',
    urlTemplate: 'https://hub.fastgit.org/{url}',
    region: tr('中国香港', 'Hong Kong, China'),
    note: tr(
      'FastGit 老节点，失效报告多；默认关闭',
      'FastGit old node, many failure reports; closed by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'download_fastgit',
    name: 'download.fastgit.org',
    urlTemplate: 'https://download.fastgit.org/{url}',
    region: tr('德国 / 欧洲', 'Germany / Europe'),
    note: tr(
      'FastGit 欧洲节点，证书/失效风险；默认关闭',
      'FastGit European node, certificate/expiry risk; turned off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'raw_gitmirror',
    name: 'raw.gitmirror.com',
    urlTemplate: 'https://raw.gitmirror.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '近期连接重置报告；默认关闭',
      'Recent connection reset reporting; turned off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_b52m',
    name: 'gh.b52m.cn',
    urlTemplate: 'https://gh.b52m.cn/{url}',
    region: tr('中国国内域名', 'China domestic domain name'),
    note: tr('近期失效报告；默认关闭', 'Recent failure reporting; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_akams',
    name: 'github.akams.cn',
    urlTemplate: 'https://github.akams.cn/{url}',
    region: tr('中国国内域名', 'China domestic domain name'),
    note: tr('近期 404 报告；默认关闭', 'Recent 404 reports; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'flash_aaswordsman',
    name: 'flash.aaswordsman.org',
    urlTemplate: 'https://flash.aaswordsman.org/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '公开清单收录，未实测；默认关闭',
      'Included in the public list, not tested; closed by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_con_sh',
    name: 'gh.con.sh',
    urlTemplate: 'https://gh.con.sh/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('曾返回错误页；默认关闭', 'Returned an error page; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'mirror_ghproxy_tr',
    name: 'mirror.ghproxy.com.tr',
    urlTemplate: 'https://mirror.ghproxy.com.tr/{url}',
    region: tr('土耳其域名', 'Turkish domain name'),
    note: tr(
      '土耳其适配候选，未实测；默认关闭',
      'Türkiye adaptation candidate, not tested; disabled by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'v4_gh_proxy_org',
    name: 'v4.gh-proxy.org',
    urlTemplate: 'https://v4.gh-proxy.org/{url}',
    region: tr('全球 IPv4', 'Global IPv4'),
    note: tr(
      'IPv4 节点；2026-12-24 实测 API 两次 200，稳定',
      'IPv4 node; Tested 2026-12-24: API 200 twice, stable',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'axisnow_gh_proxy_org',
    name: 'axisnow.gh-proxy.org',
    urlTemplate: 'https://axisnow.gh-proxy.org/{url}',
    region: tr('全球 AxisNow', 'Global AxisNow'),
    note: tr(
      '2026-12-24 实测 API 两次 200，稳定',
      'Tested 2026-12-24: API 200 twice, stable',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_icu',
    name: 'ghproxy.icu',
    urlTemplate: 'https://ghproxy.icu/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 API 两次 200；favicon 404，下载待真机',
      'Tested 2026-12-24: API 200 twice; favicon 404, download untested on device',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghdd_862510',
    name: 'ghdd.862510.xyz',
    urlTemplate: 'https://ghdd.862510.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测连接失败，默认关闭',
      'Tested 2026-12-24:connection failed, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'getgit_love8yun',
    name: 'getgit.love8yun.eu.org',
    urlTemplate: 'https://getgit.love8yun.eu.org/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 404，默认关闭',
      'Tested 2026-12-24: 404, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'z321_777',
    name: '777.z321.cc.cd',
    urlTemplate: 'https://777.z321.cc.cd/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 favicon 200、API 一次 403，默认关闭',
      'Tested 2026-12-24: favicon 200, API 403 once, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gg_z321',
    name: 'gg.z321.cc.cd',
    urlTemplate: 'https://gg.z321.cc.cd/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 404，默认关闭',
      'Tested 2026-12-24: 404, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_noki',
    name: 'gh.noki.icu',
    urlTemplate: 'https://gh.noki.icu/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 API 206、favicon 403，默认关闭',
      'Tested 2026-12-24: API 206, favicon 403, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'api_gitproxy_dev',
    name: 'api.gitproxy.dev',
    urlTemplate: 'https://api.gitproxy.dev/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测不稳定（403/206），默认关闭',
      'Tested 2026-12-24:unstable (403/206), off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_acmsz',
    name: 'gh.acmsz.top',
    urlTemplate: 'https://gh.acmsz.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 favicon 200、API 一次 403，默认关闭',
      'Tested 2026-12-24: favicon 200, API 403 once, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_07150721',
    name: 'gh.07150721.xyz',
    urlTemplate: 'https://gh.07150721.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 favicon 530，默认关闭',
      'Tested 2026-12-24: favicon 530, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cdn_gh_proxy_com',
    name: 'cdn.gh-proxy.com',
    urlTemplate: 'https://cdn.gh-proxy.com/{url}',
    region: tr('全球 CDN', 'Global CDN'),
    note: tr(
      '2026-12-24 实测 302 跳转，默认关闭',
      'Tested 2026-12-24: 302 redirect, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_felicity',
    name: 'ghproxy.felicity.land',
    urlTemplate: 'https://ghproxy.felicity.land/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 favicon 530，默认关闭',
      'Tested 2026-12-24: favicon 530, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_cnxiaobai',
    name: 'github.cnxiaobai.com',
    urlTemplate: 'https://github.cnxiaobai.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 403，默认关闭',
      'Tested 2026-12-24: 403, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_sixyin',
    name: 'gh.sixyin.com',
    urlTemplate: 'https://gh.sixyin.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 403，默认关闭',
      'Tested 2026-12-24: 403, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_dpik',
    name: 'gh.dpik.top',
    urlTemplate: 'https://gh.dpik.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 404，默认关闭',
      'Tested 2026-12-24: 404, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_chenc',
    name: 'github.chenc.dev',
    urlTemplate: 'https://github.chenc.dev/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测超时，默认关闭',
      'Tested 2026-12-24:timeout, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitproxy_127731',
    name: 'gitproxy.127731.xyz',
    urlTemplate: 'https://gitproxy.127731.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 API 429 限流，默认关闭',
      'Tested 2026-12-24: API 429 rate-limited, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_nxnow',
    name: 'gh.nxnow.top',
    urlTemplate: 'https://gh.nxnow.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测超时，默认关闭',
      'Tested 2026-12-24:timeout, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghgo_de5',
    name: 'ghgo.de5.net',
    urlTemplate: 'https://ghgo.de5.net/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 400，默认关闭',
      'Tested 2026-12-24: 400, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_meali',
    name: 'gh.meali.top',
    urlTemplate: 'https://gh.meali.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 403/连接失败，默认关闭',
      'Tested 2026-12-24: 403/connection failed, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'xget_xixu',
    name: 'xget.xi-xu.me',
    urlTemplate: 'https://xget.xi-xu.me/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测 302 跳转，默认关闭',
      'Tested 2026-12-24: 302 redirect, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_tbedu',
    name: 'github.tbedu.top',
    urlTemplate: 'https://github.tbedu.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-24 实测连接失败，默认关闭',
      'Tested 2026-12-24:connection failed, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hub_incept',
    name: 'hub.incept.pw',
    urlTemplate: 'https://hub.incept.pw/{url}',
    region: tr('中国香港', 'Hong Kong, China'),
    note: tr(
      '2026-12-24 实测 302 跳转，默认关闭',
      'Tested 2026-12-24: 302 redirect, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'download_incept',
    name: 'download.incept.pw',
    urlTemplate: 'https://download.incept.pw/{url}',
    region: tr('中国香港', 'Hong Kong, China'),
    note: tr(
      '2026-12-24 实测 302 跳转，默认关闭',
      'Tested 2026-12-24: 302 redirect, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cd_gh_proxy_org',
    name: 'cd.gh-proxy.org',
    urlTemplate: 'https://cd.gh-proxy.org/{url}',
    region: tr('全球 CDN', 'Global CDN'),
    note: tr(
      '2026-12-24 实测连接失败，默认关闭',
      'Tested 2026-12-24:connection failed, off by default',
    ),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'githubproxy_cc',
    name: 'githubproxy.cc',
    urlTemplate: 'https://githubproxy.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12 五轮实测入选；发布版/原始文件 下载，接口未核实不作搜索',
      'Selected in Dec 2026 throughput tests; Release/raw files download, API unverified',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_cn',
    name: 'gh-proxy.cn',
    urlTemplate: 'https://gh-proxy.cn/github/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理（base 多一段 /github/）',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy (/github/ base)',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'eo_gh_proxy_cn',
    name: 'eo.gh-proxy.cn',
    urlTemplate: 'https://eo.gh-proxy.cn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '仅原始文件模板型；只作原始文件用途不下载安装包',
      'Raw-template only; raw use only, no APK download',
    ),
    supportsSearch: false,
    supportsDownload: false,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_cn',
    name: 'ghproxy.cn',
    urlTemplate: 'https://ghproxy.cn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_sakuramoe',
    name: 'ghproxy.sakuramoe.dev',
    urlTemplate: 'https://ghproxy.sakuramoe.dev/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_996986',
    name: 'gh.996986.xyz',
    urlTemplate: 'https://gh.996986.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_zzrbk',
    name: 'github.zzrbk.xyz',
    urlTemplate: 'https://github.zzrbk.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'git_951959483',
    name: 'git.951959483.xyz',
    urlTemplate: 'https://git.951959483.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'git_820828',
    name: 'git.820828.xyz',
    urlTemplate: 'https://git.820828.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_shiina_rimo',
    name: 'gh.shiina-rimo.cafe',
    urlTemplate: 'https://gh.shiina-rimo.cafe/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_39_al',
    name: 'gh.39.al',
    urlTemplate: 'https://gh.39.al/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_ihnic',
    name: 'github.ihnic.com',
    urlTemplate: 'https://github.ihnic.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gp_871201',
    name: 'gp.871201.xyz',
    urlTemplate: 'https://gp.871201.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'proxy_baguoyuyan',
    name: 'proxy.baguoyuyan.com',
    urlTemplate: 'https://proxy.baguoyuyan.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_880824',
    name: 'github.880824.xyz',
    urlTemplate: 'https://github.880824.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_padao',
    name: 'gh.padao.fun',
    urlTemplate: 'https://gh.padao.fun/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_skybyte',
    name: 'ghproxy.mirror.skybyte.me',
    urlTemplate: 'https://ghproxy.mirror.skybyte.me/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'hub_ddayh',
    name: 'hub.ddayh.com',
    urlTemplate: 'https://hub.ddayh.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_1ms',
    name: 'github.1ms.xx.kg',
    urlTemplate: 'https://github.1ms.xx.kg/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_crdz',
    name: 'github.crdz.eu.org',
    urlTemplate: 'https://github.crdz.eu.org/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_lsdfxdk',
    name: 'github.lsdfxdk.nyc.mn',
    urlTemplate: 'https://github.lsdfxdk.nyc.mn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_boringhex',
    name: 'github.boringhex.top',
    urlTemplate: 'https://github.boringhex.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_198962',
    name: 'gh.198962.xyz',
    urlTemplate: 'https://gh.198962.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_xzhouqd',
    name: 'ghproxy.xzhouqd.com',
    urlTemplate: 'https://ghproxy.xzhouqd.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'kenyu_ggff',
    name: 'kenyu.ggff.net',
    urlTemplate: 'https://kenyu.ggff.net/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_788787',
    name: 'github.788787.xyz',
    urlTemplate: 'https://github.788787.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ggg_clwap',
    name: 'ggg.clwap.dpdns.org',
    urlTemplate: 'https://ggg.clwap.dpdns.org/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；免费子域寿命风险，探活熔断兜底',
      'Passed Nov 2026 batch tests; free subdomain lifespan risk, probe circuit-breaks',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'githubproxy_gohj99',
    name: 'githubproxy.gohj99.site',
    urlTemplate: 'https://githubproxy.gohj99.site/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'mousegithubproxy',
    name: 'mousegithubproxy.cc.cd',
    urlTemplate: 'https://mousegithubproxy.cc.cd/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理（含 clone）',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy (incl. clone)',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'eogh_719831',
    name: 'eogh.719831.xyz',
    urlTemplate: 'https://eogh.719831.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_jjj',
    name: 'gh.jjj.gv.uy',
    urlTemplate: 'https://gh.jjj.gv.uy/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理（含 clone）',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy (incl. clone)',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_proxy_lixxing',
    name: 'github-proxy.lixxing.top',
    urlTemplate: 'https://github-proxy.lixxing.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-11 批量实测通过；发布版/原始文件 前缀代理',
      'Passed Nov 2026 batch tests; Release/raw files prefix proxy',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_al_gitwarp',
    name: 'gh-al.gitwarp.top',
    urlTemplate: 'https://gh-al.gitwarp.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      'GitWarp 节点；2026-11 批量实测通过',
      'GitWarp node; passed Nov 2026 batch tests',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'github_tbap',
    name: 'github.tbap.top',
    urlTemplate: 'https://github.tbap.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 公开测速正常约 11MB/s',
      'Dec 2026 public speed test ok, about 11MB/s',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'cdn_akaere',
    name: 'cdn.akaere.online',
    urlTemplate: 'https://cdn.akaere.online/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 公开测速正常约 9MB/s',
      'Dec 2026 public speed test ok, about 9MB/s',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'down_mxw',
    name: 'down.mxw.xx.kg',
    urlTemplate: 'https://down.mxw.xx.kg/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 公开测速正常约 8MB/s',
      'Dec 2026 public speed test ok, about 8MB/s',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'g_z321',
    name: 'g.z321.cc.cd',
    urlTemplate: 'https://g.z321.cc.cd/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 公开测速正常约 6.5MB/s',
      'Dec 2026 public speed test ok, about 6.5MB/s',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'free_cn_eu',
    name: 'free.cn.eu.org',
    urlTemplate: 'https://free.cn.eu.org/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 公开测速正常约 1.9MB/s',
      'Dec 2026 public speed test ok, about 1.9MB/s',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'api_kkgithub',
    name: 'api.kkgithub.com',
    urlTemplate: 'https://api.kkgithub.com/{apiPath}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '接口替换型专用；只走匿名请求，永不带令牌/凭据',
      'API replacement only; anonymous GET/HEAD only, never carries token/credentials',
    ),
    supportsSearch: true,
    supportsDownload: false,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_qninq',
    name: 'gh.qninq.cn',
    urlTemplate: 'https://gh.qninq.cn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '单源实测最快待复测；观察池默认开、探活门控转正',
      'Fastest in single-source test, needs retest; watch pool on by default, probe-gated promotion',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'git_669966',
    name: 'git.669966.xyz',
    urlTemplate: 'https://git.669966.xyz/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12-26 测速间歇；观察池默认开、探活门控转正',
      'Intermittent in Dec 2026 tests; watch pool on by default, probe-gated promotion',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  // ---- beta34 B 级观察池扩容（用户定版：增加更多默认开启
  // 的镜像）：以下线路默认开启入池，但参与选线必须先过
  // 运行时探活+内容校验+Range 检测连续通过自动转正
  // （watchPoolMirrorIds 门控），通不过自动熔断垫底/降回
  // 观察；启动只测 Top、观察线懒测不抢带宽。广告页黑
  // 名单与已死线永不默认开。API 型只走匿名 GET/HEAD。
  Mirror(
    id: 'six_github',
    name: '6github.com',
    urlTemplate: 'https://6github.com{path}',
    region: tr('社区节点', 'Community node'),
    note: tr('整站镜像新站无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'api_six_github',
    name: 'api.6github.com',
    urlTemplate: 'https://api.6github.com/{apiPath}',
    region: tr('社区节点', 'Community node'),
    note: tr('接口替换型；只走匿名请求永不带令牌；观察池门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: true,
    supportsDownload: false,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'raw_six_github',
    name: 'raw.6githubusercontent.com',
    urlTemplate: 'https://raw.6githubusercontent.com{path}',
    region: tr('社区节点', 'Community node'),
    note: tr('原始文件替换型；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_gdpicp',
    name: 'gh-proxy.gdpicp.top',
    urlTemplate: 'https://gh-proxy.gdpicp.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('官方示例节点随时限流；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_proxy_geekertao',
    name: 'gh-proxy.geekertao.top',
    urlTemplate: 'https://gh-proxy.geekertao.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('支持 API、免费额度曾刷爆；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gh_geekertao',
    name: 'gh.geekertao.top',
    urlTemplate: 'https://gh.geekertao.top/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('Geekertao 节点；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'rapidgit',
    name: 'rapidgit.jjda.de5.net',
    urlTemplate: 'https://rapidgit.jjda.de5.net/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'fastgithub_ccwu',
    name: 'fastgithub.ccwu.cc',
    urlTemplate: 'https://fastgithub.ccwu.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitmirror_root',
    name: 'gitmirror.com',
    urlTemplate: 'https://gitmirror.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('根域形态待核实；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'webcache_cn',
    name: 'www.webcache.cn',
    urlTemplate: 'https://www.webcache.cn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('形态待核实；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_kj99885',
    name: 'ghproxy.kj99885.com',
    urlTemplate: 'https://ghproxy.kj99885.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_kj99886',
    name: 'ghproxy.kj99886.com',
    urlTemplate: 'https://ghproxy.kj99886.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_dtops',
    name: 'ghproxy.dtops.co',
    urlTemplate: 'https://ghproxy.dtops.co/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'ghproxy_onekey',
    name: 'ghproxy.onekey.sh',
    urlTemplate: 'https://ghproxy.onekey.sh/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitdl_cn',
    name: 'gitdl.cn',
    urlTemplate: 'https://gitdl.cn/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('社区节点无测速；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitcdn_xyz',
    name: 'gitcdn.xyz',
    urlTemplate: 'https://gitcdn.xyz/repo{path}',
    region: tr('社区节点', 'Community node'),
    note: tr('原始文件 CDN 替换型；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
  Mirror(
    id: 'gitcdn_link',
    name: 'gitcdn.link',
    urlTemplate: 'https://gitcdn.link/repo{path}',
    region: tr('社区节点', 'Community node'),
    note: tr('原始文件 CDN 替换型；观察池探活门控', 'Watch pool, probe-gated promotion'),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
];

final defaultMirrorOrder = [for (final m in builtinMirrors) m.id];

/// 初始设定 14 条线路（用户定版：一直保留为默认集，可开关
/// 不删除；导入/自定义只增自己的线路，不削减现有池）。
/// 取内置池前 14 条默认开启优质线路。
final initialMirrorIds = [
  for (final m in builtinMirrors.where((m) => m.defaultEnabled).take(14)) m.id,
];

/// 用户导入/自定义镜像线路（可增删改、开关，独立于内置池）。
class CustomMirror {
  const CustomMirror({
    required this.id,
    required this.name,
    required this.urlTemplate,
    this.enabled = true,
  });

  final String id;
  final String name;
  final String urlTemplate;
  final bool enabled;

  Mirror toMirror() => Mirror(
    id: id,
    name: name,
    urlTemplate: urlTemplate,
    region: tr('我的线路', 'My route'),
    note: tr('导入/自定义线路', 'Imported/custom route'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: enabled,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'urlTemplate': urlTemplate,
    'enabled': enabled,
  };

  static CustomMirror? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final name = raw['name'];
    final template = raw['urlTemplate'] ?? raw['template'] ?? raw['url'];
    if (id is! String || template is! String) return null;
    if (!RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(id)) return null;
    // 自定义 id 与内置重名一律拒绝：mirrorById 先查内置，
    // 重名自定义会被内置遮蔽（开关/顺序指向的不是用户
    // 填的模板），导入包也可借内置 id 冒充官方线路。
    if (builtinMirrorById.containsKey(id)) return null;
    if (!isValidMirrorTemplate(template) || isBannedMirrorTemplate(template)) {
      return null;
    }
    return CustomMirror(
      id: id,
      name: name is String && name.trim().isNotEmpty
          ? name.trim()
          : Uri.tryParse(template)?.host ?? id,
      urlTemplate: template.trim(),
      enabled: raw['enabled'] != false,
    );
  }

  CustomMirror copyWith({String? name, String? urlTemplate, bool? enabled}) =>
      CustomMirror(
        id: id,
        name: name ?? this.name,
        urlTemplate: urlTemplate ?? this.urlTemplate,
        enabled: enabled ?? this.enabled,
      );
}

/// 自定义线路注册表（settings 同步写入，选线层只读）。
List<CustomMirror> customMirrorRegistry = const [];

void syncCustomMirrors(List<CustomMirror> mirrors) {
  // 注册表入口同样拒绝与内置重名的自定义 id（不经
  // fromJson 直接构造/旧存档恢复的条目也不得遮蔽内置），
  // 自定义之间重名只保留第一条，防顺序/开关指向歧义。
  final builtinIds = builtinMirrorById.keys.toSet();
  final seen = <String>{};
  customMirrorRegistry = List.unmodifiable([
    for (final m in mirrors)
      if (!builtinIds.contains(m.id) && seen.add(m.id)) m,
  ]);
}

final defaultMirrorDisabled = [
  for (final m in builtinMirrors)
    if (!m.defaultEnabled) m.id,
];

/// 广告页伪装域名黑名单（2026-12-26 exhaustive 报告）：
/// 永不入池——内置目录不得含、后端补充列表命中即丢弃，
/// 防广告页冒充镜像返回 HTML 污染选线/下载。
const bannedMirrorHosts = <String>{'gitproxy.click', 'ghproxy.cfd', 'ghpr.cc'};

/// 主机是否命中广告页黑名单（含任意子域，审计 P0：
/// 只比精确 host 时 `x.gitproxy.click` 即可绕过）。
/// 尾点归一（`gitproxy.click.` 同样命中），大小写不敏感；
/// `notgitproxy.click`/`gitproxy.click.evil.com` 不误伤。
bool isBannedMirrorHost(String host) {
  var h = host.trim().toLowerCase();
  if (h.endsWith('.')) h = h.substring(0, h.length - 1);
  return bannedMirrorHosts.any((b) => h == b || h.endsWith('.$b'));
}

/// 模板主机是否命中广告页黑名单（纯逻辑可单测）。
bool isBannedMirrorTemplate(String template) {
  final host = Uri.tryParse(template.trim())?.host ?? '';
  return isBannedMirrorHost(host);
}

/// 镜像模板合法性（审计 P0，纯逻辑可单测）：只认 https、
/// 主机非空、无 userinfo、无显式端口、无 fragment、无空白/
/// 控制字符，长度封顶；占位符只许已知四种且恰好一个
/// （`{url}`/`{urlWithoutScheme}`/`{path}`/`{apiPath}`），
/// 未知占位符/多占位符/裸花括号一律拒绝——后端或备份
/// 注入任意模板不得把流量改写到未校验形态。无占位符的
/// 纯拼接模板同样拒绝（无法确认拼接点语义）。
bool isValidMirrorTemplate(String raw) {
  final t = raw.trim();
  if (t.isEmpty || t.length > 512) return false;
  if (RegExp(r'[\s\x00-\x1f\x7f]').hasMatch(t)) return false;
  const known = ['{urlWithoutScheme}', '{apiPath}', '{path}', '{url}'];
  var placeholders = 0;
  var rest = t;
  for (final ph in known) {
    placeholders += ph.allMatches(rest).length;
    rest = rest.replaceAll(ph, '');
  }
  if (placeholders != 1 || rest.contains('{') || rest.contains('}')) {
    return false;
  }
  final probe = t
      .replaceAll('{url}', 'https://github.com/')
      .replaceAll('{urlWithoutScheme}', 'github.com/')
      .replaceAll('{apiPath}', 'zen')
      .replaceAll('{path}', '/');
  final uri = Uri.tryParse(probe);
  if (uri == null ||
      uri.scheme.toLowerCase() != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasPort ||
      uri.hasFragment) {
    return false;
  }
  // 冒充官方主机拒绝：镜像模板不得直接指向 github.com/
  // api.github.com 本身（会把镜像流量伪装成官方直连）。
  final host = uri.host.toLowerCase();
  if (host == 'github.com' || host == 'api.github.com') return false;
  return true;
}

/// 后端补充镜像 id 合法性（审计 P0）：小写字母/数字开头，
/// 只含小写字母/数字/下划线/连字符，长度 1~64；与内置
/// 目录 id 冲突的一律拒绝（防后端冒充内置线路改模板）。
bool isValidBackendMirrorId(String id) =>
    RegExp(r'^[a-z0-9][a-z0-9_-]{0,63}$').hasMatch(id) &&
    mirrorById(id) == null;

/// beta33 死线降级名单：曾默认开、2026-12-26 复测已死/
/// 已关停的线路，升级迁移时移出默认开启（用户可在设置里
/// 重新开启，探活通过会自动回到选线）。其余死线本就默认关。
const beta33DeadDowngradeMirrorIds = <String>['ghproxy_com', 'hub_gitmirror'];

/// 观察池镜像（beta34 用户定版：增加更多默认开启的镜像）：
/// 默认开启入池，但参与选线必须先过运行时探活+内容校验+
/// Range 检测（probeMirrorLatency 既有判据）连续
/// [watchPromoteStreak] 次通过自动转正；探活失败自动降回
/// 观察（连续成功清零、延迟 -1 熔断垫底）。未转正前
/// resolveMirrors 默认不放行参与下载/搜索选线，探针名单
/// 经 includeWatch 懒测（每轮至多 2 条不抢带宽）。
const watchPoolMirrorIds = <String>{
  'gh_qninq',
  'git_669966',
  'six_github',
  'api_six_github',
  'raw_six_github',
  'gh_proxy_gdpicp',
  'gh_proxy_geekertao',
  'gh_geekertao',
  'rapidgit',
  'fastgithub_ccwu',
  'gitmirror_root',
  'webcache_cn',
  'ghproxy_kj99885',
  'ghproxy_kj99886',
  'ghproxy_dtops',
  'ghproxy_onekey',
  'gitdl_cn',
  'gitcdn_xyz',
  'gitcdn_link',
};

/// 观察线转正所需连续探活成功次数。
const watchPromoteStreak = 2;

/// 观察线连续探活成功计数（state 持久化）。
final Map<String, int> watchProbeStreaks = {};

/// 后端补充镜像观察池（审计 P0）：后端新增线路默认观察，
/// 探活+内容校验连续通过 [watchPromoteStreak] 次才转正
/// 默认开参与选线；未转正只展示不选线。id 由
/// backendSupplementaryMirrors 校验通过后登记于此。
final Set<String> backendWatchMirrorIds = {};

bool isWatchPoolMirror(String id) =>
    watchPoolMirrorIds.contains(id) || backendWatchMirrorIds.contains(id);

/// 是否已转正可参与选线：非观察线恒真；观察线需连续
/// 成功达标。
bool isWatchPromoted(String id) =>
    !isWatchPoolMirror(id) ||
    (watchProbeStreaks[id] ?? 0) >= watchPromoteStreak;

Map<String, Object?> watchProbeStreaksToJson() => {
  for (final e in watchProbeStreaks.entries)
    // 后端补充镜像 id 加命名空间落盘：恢复时与任意
    // 非法 id 区分，重启后后端列表重新登记即可续计数。
    (backendWatchMirrorIds.contains(e.key) ? 'backend:${e.key}' : e.key):
        e.value,
};

void restoreWatchProbeStreaksJson(Map<String, dynamic> json) {
  for (final e in json.entries.take(512)) {
    var id = e.key;
    if (id.startsWith('backend:')) {
      id = id.substring('backend:'.length);
      if (!isValidBackendMirrorId(id)) continue;
    } else if (!watchPoolMirrorIds.contains(id)) {
      continue;
    }
    if (e.value is! num) continue;
    final v = (e.value as num).toInt();
    // 恢复值钳到转正上限（审计：手改/旧存档刷高计数
    // 不得越过 watchPromoteStreak 冒充多轮连续通过）。
    if (v > 0) watchProbeStreaks[id] = v.clamp(1, watchPromoteStreak);
  }
}

Mirror? mirrorById(String id) {
  final builtin = builtinMirrorById[id];
  if (builtin != null) return builtin;
  for (final m in customMirrorRegistry) {
    if (m.id == id) return m.toMirror();
  }
  return null;
}

/// 按用户顺序/启停解析镜像；[forSearch]/[forDownload] 过滤用途。
List<Mirror> resolveMirrors(
  List<String> order,
  List<String> disabled, {
  bool forSearch = false,
  bool forDownload = false,
  bool includeUnpromotedWatch = false,
}) {
  final off = disabled.toSet();
  // 自定义线路的 enabled 是其自身开关：禁用条目即使仍
  // 留在用户顺序表 order 里也不得解析进选线（旧逻辑只
  // 在尾部追加时查 enabled，order 命中即绕过开关）。
  final disabledCustomIds = {
    for (final m in customMirrorRegistry)
      if (!m.enabled) m.id,
  };
  final seen = <String>{};
  final out = <Mirror>[];
  for (final id in [
    ...order,
    ...defaultMirrorOrder,
    for (final m in customMirrorRegistry)
      if (m.enabled) m.id,
  ]) {
    if (!seen.add(id) || off.contains(id) || disabledCustomIds.contains(id)) {
      continue;
    }
    final m = mirrorById(id);
    if (m == null) continue;
    if (forSearch && !m.supportsSearch) continue;
    if (forDownload && !m.supportsDownload) continue;
    // 观察池门控：未转正不参与选线（探针名单显式放行）。
    if (!includeUnpromotedWatch && !isWatchPromoted(m.id)) continue;
    out.add(m);
  }
  return out;
}

/// 线路连接延迟单一数据源（毫秒，lhj 定版；找茬 P1-4）：
/// 镜像与加速线路（含直连/CDN/自填）共用这一张表，测速只写
/// 这里、选线只读这里。旧实现镜像表与加速表各一份、启动时
/// 同一旧值灌两表、测速只更新一表，合并落盘时旧值盖新值，
/// 选线长期用旧延迟。每次进软件后台静默测一轮，下载/搜索
/// 镜像按延迟从低到高自动排序；官方直连仍默认优先，镜像只
/// 作失败/20 秒零数据后的真切换线路。测不到的排最后，不删除、
/// 不冒充可用。结果由 state 持久化，下次进软件先用旧序。
final Map<String, int> routeLatencyMs = {};

/// 每条延迟的测得时刻（epoch 毫秒）：合并/恢复时新值优先，
/// 迟到的旧快照不得盖掉本轮新测值。
final Map<String, int> routeLatencyAtMs = {};

/// 线路吞吐评分（字节/秒，EWMA）：探针 Range 小样本
/// （favicon 最多读 32KB）实测正文吞吐记入选线评分。
/// 旧选线只看 favicon 首包延迟，延迟低但正文滴漏的线路
/// 排最前、下载几十 KB/s 拖几十分钟（2026-12-26 慢问题
/// P0）。样本小只作粗档惩罚（见 [routeScoreMs]），不冒充
/// 精确带宽；无样本不惩罚到垫底，只加未知惩罚。
final Map<String, int> routeThroughputBps = {};

/// 探针 Range 小样本上限：只读前 32KB 测吞吐，启动探针
/// Top 8×32KB 封顶，不为测速烧慢网带宽。
const routeProbeSampleBytes = 32 * 1024;

/// 小样本吞吐换算（纯逻辑可单测）：样本不足 2KB 或耗时
/// 非正返回 0（无样本）；耗时下限 20ms 防一包到齐算出
/// 天文数字，吞吐封顶 100MB/s。粗档评分用，噪声可接受。
int routeSampleThroughputBps({required int bytes, required Duration elapsed}) {
  if (bytes < 2048 || elapsed <= Duration.zero) return 0;
  final ms = elapsed.inMilliseconds < 20 ? 20 : elapsed.inMilliseconds;
  final bps = bytes * 1000 ~/ ms;
  return bps > 100 * 1024 * 1024 ? 100 * 1024 * 1024 : bps;
}

/// 记入一条吞吐样本（EWMA α=0.5）：单次样本噪声大，
/// 与历史各占一半平滑；非正样本不记（不把未知写成 0
/// 误杀线路）。测失败只记延迟 -1，不清吞吐（线路恢复
/// 后旧吞吐仍可参考，延迟档位已把它垫底）。
void recordRouteThroughput(String id, int bps) {
  if (bps <= 0) return;
  final old = routeThroughputBps[id];
  routeThroughputBps[id] = old == null ? bps : (old + bps) ~/ 2;
}

/// 选线分桶（beta34）：同一镜像在 WiFi 与不同运营商蜂窝下
/// 快慢差异大，全局单表换网后排序失真。按当前网络分桶记忆
/// 延迟，换网切桶排序；当前桶无该线路数据时回退全局表
/// [routeLatencyMs]，无桶数据不劣于旧行为。
/// 桶键见 [routeBucketKey]：`wifi`/`ethernet`/`other` 不带
/// 运营商，蜂窝为 `cellular:<小写运营商名>`。
/// 由 state 启动/换网时经 PlatformBridge.networkBucket()
/// 刷新 [currentRouteBucket]（可传原生原始串，内部规范化）；
/// `unknown`（未探明/通道失败）只写全局表、不建桶。
String currentRouteBucket = 'unknown';

/// 分桶延迟表：桶键 -> 线路 id -> 延迟毫秒（-1 测失败）。
/// 与全局表同步写入（见 [recordRouteLatency]），由 state
/// 经 [routeLatencyBucketsToJson] 持久化、启动时
/// [restoreRouteLatencyBucketsJson] 恢复。
final Map<String, Map<String, int>> routeLatencyBuckets = {};

/// 分桶表防膨胀上限：桶数与每桶条数。正常只有 wifi/
/// ethernet/other + 少数运营商桶，16 桶足够；每桶 256 条
/// 覆盖全部内置镜像+加速线路。写入超限淘汰最久未更新的
/// 桶/条目，恢复超限截断，不让落盘文件无限长大。
const maxRouteLatencyBuckets = 16;
const maxRouteLatencyBucketEntries = 256;

/// 桶键规范化（纯函数）：wifi/ethernet 不带运营商；
/// cellular 带小写运营商名（去首尾空白、内部空白折叠为
/// 单空格，`China Mobile` 与 `CHINA  MOBILE` 同桶），
/// 运营商为空记 `cellular:unknown`；`other` 原样；
/// 其余无法识别的传输类型记 `unknown`（不建桶）。
String routeBucketKey(String transport, String operator) {
  final t = transport.trim().toLowerCase().replaceAll(RegExp(r'[\s_-]+'), '');
  switch (t) {
    case 'wifi':
      return 'wifi';
    case 'ethernet':
      return 'ethernet';
    case 'cellular':
    case 'mobile':
      final op = operator.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
      return 'cellular:${op.isEmpty ? 'unknown' : op}';
    case 'other':
      return 'other';
    case 'offline':
      return 'offline';
    default:
      return 'unknown';
  }
}

/// 把原生返回的桶串（如 `cellular:China Mobile`）规范化为
/// 桶键；空串/无法识别返回 `unknown`。state 刷新
/// [currentRouteBucket] 时可直接赋值原始串，读写内部都会
/// 经此规范化，显式调用只是让落盘/日志口径一致。
String normalizeRouteBucket(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 'unknown';
  final sep = s.indexOf(':');
  if (sep < 0) return routeBucketKey(s, '');
  return routeBucketKey(s.substring(0, sep), s.substring(sep + 1));
}

/// 当前生效桶键（[currentRouteBucket] 规范化后）。
String get _effectiveRouteBucket => normalizeRouteBucket(currentRouteBucket);

/// 旧名别名：与 [routeLatencyMs] 是同一张表（同一对象），
/// 不是第二份拷贝，写任一处另一处即时可见。
Map<String, int> get mirrorLatencyMs => routeLatencyMs;

/// 观察线 streak 同轮去重窗口：同一轮探针（启动加速
/// 探针与镜像探针并发/紧邻、后端补充懒测与手动测速
/// 撞车）对同一线路的多次成功只计一次，防一轮刷满
/// [watchPromoteStreak] 冒充连续多轮通过。探针调用方
/// 传本轮开始时刻作 atMs；与上次计数时刻相同或相隔
/// 不足本窗口（含迟到的旧时刻）不重复计数。未传
/// atMs 的直接调用按单次事件计数（兼容既有调用方）。
const watchStreakDedupWindowMs = 60 * 1000;

/// 每条观察线最近一次 streak 计数的轮次时刻（去重用，
/// 不落盘；失败清零时一并清除，下一轮重新计数）。
final Map<String, int> _watchStreakCountedAtMs = {};

/// 写入一条新测延迟并记时刻（测速统一走这里）。
/// 同时写入当前网络桶（桶为 unknown 时只写全局表）：
/// 桶与条目按更新顺序排队，超上限淘汰最久未更新者，
/// 当前桶/刚写入条目永远保留。
void recordRouteLatency(String id, int ms, {int? atMs}) {
  // 观察池转正/降回：探活成功连续计数（同轮去重、
  // 封顶转正上限）、失败清零。
  if (isWatchPoolMirror(id)) {
    if (ms >= 0) {
      final lastCountedAt = _watchStreakCountedAtMs[id];
      final sameRound =
          atMs != null &&
          lastCountedAt != null &&
          atMs - lastCountedAt < watchStreakDedupWindowMs;
      if (!sameRound) {
        watchProbeStreaks[id] = ((watchProbeStreaks[id] ?? 0) + 1).clamp(
          1,
          watchPromoteStreak,
        );
        if (atMs != null) _watchStreakCountedAtMs[id] = atMs;
      }
    } else {
      watchProbeStreaks.remove(id);
      _watchStreakCountedAtMs.remove(id);
    }
  }
  routeLatencyMs[id] = ms;
  routeLatencyAtMs[id] = atMs ?? DateTime.now().millisecondsSinceEpoch;
  final bucket = _effectiveRouteBucket;
  if (bucket == 'unknown') return;
  // 先摘下再放回队尾：插入序即最近更新序，淘汰取队首。
  final entries = routeLatencyBuckets.remove(bucket) ?? <String, int>{};
  entries.remove(id);
  entries[id] = ms;
  while (entries.length > maxRouteLatencyBucketEntries) {
    entries.remove(entries.keys.first);
  }
  routeLatencyBuckets[bucket] = entries;
  while (routeLatencyBuckets.length > maxRouteLatencyBuckets) {
    routeLatencyBuckets.remove(routeLatencyBuckets.keys.first);
  }
}

/// 当前网络下某线路的生效延迟：优先当前桶（本网测失败
/// -1 也优先于全局测通值，换网后不拿别网成绩冒充），
/// 桶内缺失回退全局表；两处都无返回 null（未测）。
int? effectiveRouteLatencyMs(String id) =>
    routeLatencyBuckets[_effectiveRouteBucket]?[id] ?? routeLatencyMs[id];

/// 分桶表落盘格式：{桶键: {线路 id: 毫秒}} 深拷贝，
/// 调用方改返回值不影响内存表。
Map<String, Object?> routeLatencyBucketsToJson() => {
  for (final e in routeLatencyBuckets.entries) e.key: {...e.value},
};

/// 从落盘恢复分桶表：校验类型（非 Map 桶、非数字延迟、
/// 空 id 一律跳过）、桶键规范化（unknown 桶不恢复）、
/// 桶数/每桶条数截断到上限防膨胀。本轮已测的内存值
/// 不被落盘旧值覆盖（同 id 已有则保留内存值），恢复
/// 只补缺失；超限的新桶/新条目直接丢弃，不淘汰内存
/// 里更新的数据。
void restoreRouteLatencyBucketsJson(Map<String, dynamic> json) {
  for (final e in json.entries) {
    final bucket = normalizeRouteBucket(e.key);
    if (bucket == 'unknown' || e.value is! Map) continue;
    var entries = routeLatencyBuckets[bucket];
    if (entries == null) {
      if (routeLatencyBuckets.length >= maxRouteLatencyBuckets) continue;
      entries = <String, int>{};
      routeLatencyBuckets[bucket] = entries;
    }
    for (final item in (e.value as Map).entries) {
      final id = item.key;
      final ms = item.value;
      if (id is! String || id.isEmpty) continue;
      if (ms is! num || !ms.isFinite) continue;
      if (entries.containsKey(id)) continue;
      if (entries.length >= maxRouteLatencyBucketEntries) break;
      entries[id] = ms.toInt();
    }
    if (entries.isEmpty) routeLatencyBuckets.remove(bucket);
  }
}

/// 清空延迟全部顶层状态（全局表/时刻表/分桶表/当前桶），
/// 仅供测试隔离，生产代码不得调用。
@visibleForTesting
void resetRouteLatencyForTest() {
  routeLatencyMs.clear();
  routeLatencyAtMs.clear();
  routeThroughputBps.clear();
  routeLatencyBuckets.clear();
  _watchStreakCountedAtMs.clear();
  currentRouteBucket = 'unknown';
}

/// 落盘格式：扁平 {id: 毫秒} 兼容旧版读取，另带 _at 时刻表
/// 与 _bps 吞吐表；旧版读新文件会忽略 _at/_bps（非数字值），
/// 新版读旧文件无时刻/吞吐。
Map<String, Object?> routeLatencyToJson() => {
  ...routeLatencyMs,
  if (routeLatencyAtMs.isNotEmpty) '_at': {...routeLatencyAtMs},
  if (routeThroughputBps.isNotEmpty) '_bps': {...routeThroughputBps},
};

/// 从落盘恢复延迟：只接受时刻不旧于现有值的数据（无时刻的
/// 旧文件视为最旧，本轮已测新值不被启动恢复的旧值覆盖）。
void restoreRouteLatencyJson(Map<String, dynamic> json) {
  final atRaw = json['_at'];
  final at = atRaw is Map ? atRaw : const {};
  final bpsRaw = json['_bps'];
  if (bpsRaw is Map) {
    for (final e in bpsRaw.entries) {
      // 本轮已测吞吐不被落盘旧值覆盖，只补缺失。
      if (e.key is String &&
          e.value is num &&
          (e.value as num) > 0 &&
          !routeThroughputBps.containsKey(e.key)) {
        routeThroughputBps[e.key as String] = (e.value as num).toInt();
      }
    }
  }
  for (final e in json.entries) {
    if (e.key == '_at' || e.key == '_bps' || e.value is! num) continue;
    final incomingAt = at[e.key] is num ? (at[e.key] as num).toInt() : 0;
    final existingAt = routeLatencyAtMs[e.key] ?? -1;
    if (incomingAt < existingAt) continue;
    routeLatencyMs[e.key] = (e.value as num).toInt();
    if (incomingAt > 0) routeLatencyAtMs[e.key] = incomingAt;
  }
}

/// 线路延迟三档（慢网 A 档防冻结）：测通（>=0）第 0 档、
/// 未测（无记录）第 1 档、测失败（-1）第 2 档。未测排在
/// 测失败之前，未测线路才有机会进探针/尝试名单被测出
/// 结果，不被一批已知死线长期挤在名单外（冻结）；测失败
/// 垫底但不删除，手动全量探针仍可复活。
int routeLatencyTier(int? latencyMs) =>
    latencyMs == null ? 1 : (latencyMs < 0 ? 2 : 0);

/// 两条延迟的三档比较：先比档位，测通档内按延迟升序；
/// 同档其余情形返回 0，调用方以原优先级顺序稳定决胜。
int compareRouteLatency(int? a, int? b) {
  final byTier = routeLatencyTier(a).compareTo(routeLatencyTier(b));
  if (byTier != 0) return byTier;
  if (a != null && b != null && a >= 0 && b >= 0) return a.compareTo(b);
  return 0;
}

/// 线路综合评分（毫秒当量，越小越优先，纯逻辑可单测）：
/// 延迟 + 吞吐粗档惩罚。吞吐 ≥512KB/s 不惩罚、≥128KB/s
/// +150、≥64KB/s +400、更低 +1000（滴漏线即使首包快也
/// 排到正常线之后）；无吞吐样本 +300（未知不垫底、也不
/// 冒充快线）。无吞吐数据时各线惩罚相同，退化为纯延迟序。
int routeScoreMs(int latencyMs, int? throughputBps) {
  final penalty = switch (throughputBps) {
    null => 300,
    >= 512 * 1024 => 0,
    >= 128 * 1024 => 150,
    >= 64 * 1024 => 400,
    _ => 1000,
  };
  return latencyMs + penalty;
}

/// 两条线路综合比较：先比延迟三档，测通档内比综合评分
/// （延迟+吞吐惩罚）；同档其余情形返回 0 稳定决胜。
int compareRouteScore(int? aLatency, int? bLatency, int? aBps, int? bBps) {
  final byTier = routeLatencyTier(aLatency)
      .compareTo(routeLatencyTier(bLatency));
  if (byTier != 0) return byTier;
  if (aLatency != null && bLatency != null && aLatency >= 0 && bLatency >= 0) {
    return routeScoreMs(aLatency, aBps).compareTo(routeScoreMs(bLatency, bBps));
  }
  return 0;
}

/// 按延迟三档+吞吐评分稳定排序：测通的低延迟/高吞吐在前，
/// 未测次之，测失败垫底；同档保持原优先级顺序。延迟取
/// 当前网络桶优先、缺失回退全局（见 [effectiveRouteLatencyMs]），
/// 换网切桶即按本网成绩排序，无桶数据等同旧全局排序。
List<Mirror> sortMirrorsByLatency(List<Mirror> mirrors) {
  final indexed = mirrors.indexed.toList();
  indexed.sort((a, b) {
    final byScore = compareRouteScore(
      effectiveRouteLatencyMs(a.$2.id),
      effectiveRouteLatencyMs(b.$2.id),
      routeThroughputBps[a.$2.id],
      routeThroughputBps[b.$2.id],
    );
    return byScore != 0 ? byScore : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 复制下载链接弹窗的镜像候选（纯逻辑可单测）：按历史
/// 延迟三档+吞吐评分（[sortMirrorsByLatency]，即测速排序）
/// 取前 [limit] 条下载镜像，逐条以模板改写资产原始直链；
/// 与原始直链相同或互相重复的改写结果去重，不带 Token
/// （改写只拼模板与原始直链）。原始直链由调用方置顶。
List<({Mirror mirror, String url, int? latencyMs})> topMirrorDownloadLinks(
  String assetUrl,
  List<Mirror> mirrors, {
  int limit = 10,
}) {
  final seen = <String>{assetUrl};
  final out = <({Mirror mirror, String url, int? latencyMs})>[];
  for (final m in sortMirrorsByLatency(mirrors)) {
    if (!m.supportsDownload) continue;
    final url = m.apply(assetUrl);
    if (!seen.add(url)) continue;
    out.add((mirror: m, url: url, latencyMs: effectiveRouteLatencyMs(m.id)));
    if (out.length >= limit) break;
  }
  return out;
}

/// 探针请求 UA：与 Api.userAgent 同值。api.dart 反向依赖
/// mirrors/accelerator，本文件直引 Api 会成循环依赖，故在此
/// 存同值常量供镜像/加速探针共用；升版本号改 Api.userAgent
/// 时须同步改这里（translate.dart 的 UA 同理）。
const routeProbeUserAgent = 'GitApps/1.8.0.33 (Windows)';

/// 探针判通判据（镜像/加速共用）：仅 HTTP 200/206 且响应
/// 不是 text/html 才算通。旧判据只排除 403/429/5xx，404/
/// 302 残留/200 的 HTML 错误页（WAF 拦截页、镜像落地页）
/// 都被当可用且因回得快排最前，下载真走时才逐线失败。
/// [contentType] 传 mimeType 或完整 Content-Type 均可。
bool isRouteProbeSuccess(int statusCode, String? contentType) {
  if (statusCode != 200 && statusCode != 206) return false;
  final mime = (contentType ?? '').split(';').first.trim().toLowerCase();
  return mime != 'text/html';
}

/// 启动探针只测 Top 8、3 并发（慢网 A 档）：默认开启的
/// 镜像有数十条，启动全量探针在大陆慢网下与首屏抢连接/
/// 带宽；按三档排序取前 8（测通低延迟优先、未测补位、
/// 测失败垫底不占启动名额）。手动测速传 full=true 全量。
const startupProbeTopN = 8;
const routeProbeConcurrency = 3;

/// 本轮探针实际要测的镜像（纯逻辑可单测）：[full] 全量
/// 原样返回；否则三档排序后截取 Top [startupProbeTopN]。
List<Mirror> startupProbeMirrors(List<Mirror> mirrors, {bool full = false}) =>
    full
    ? List.of(mirrors)
    : sortMirrorsByLatency(mirrors).take(startupProbeTopN).toList();

/// 探针内容校验（防广告页/仿冒，纯逻辑可单测）：探针
/// 请求 github.com/favicon.ico，响应首字节须是 ICO/PNG/
/// GIF/JPEG 魔数之一；HTML/XML/纯文本（广告页、拦截页、
/// 落地页即使伪装 Content-Type）一律判不可用。空响应
/// 同样不可用。
bool isProbeFaviconContent(List<int> head) {
  if (head.length < 3) return false;
  // ICO: 00 00 01 00；PNG: 89 50 4E 47；GIF: 47 49 46；
  // JPEG: FF D8 FF。
  if (head[0] == 0 && head[1] == 0 && head[2] == 1) return true;
  if (head[0] == 0x89 && head[1] == 0x50 && head[2] == 0x4E) return true;
  if (head[0] == 0x47 && head[1] == 0x49 && head[2] == 0x46) return true;
  if (head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF) return true;
  return false;
}

bool _probingMirrors = false;

/// 后台静默连接性测试：对已开启的下载镜像逐个发极小请求
/// （Range 0-0，只等响应头），3 路并发、单源 4 秒超时，
/// 不弹窗、不阻塞启动、不带 Token。默认只测三档排序
/// Top 8（启动口径），手动全量传 [full]=true。
/// 返回本轮结果供持久化。
Future<Map<String, int>> probeMirrorLatency(
  List<Mirror> input, {
  bool full = false,
  bool duringDownload = false,
}) async {
  // 登录流程进行时暂停后台测速（同 probeAccelerator 口径）。
  if (backgroundWorkPaused) return Map.of(mirrorLatencyMs);
  var mirrors = startupProbeMirrors(input, full: full);
  if (!full) {
    // 观察线懒测：每轮至多补 2 条未转正观察线探活转正，
    // 不抢启动带宽；手动全量测速覆盖全部。
    final inList = mirrors.map((m) => m.id).toSet();
    final watch = input
        .where((m) => isWatchPoolMirror(m.id) && !isWatchPromoted(m.id))
        .where((m) => !inList.contains(m.id))
        .take(2)
        .toList();
    mirrors = [...mirrors, ...watch];
  }
  if (_probingMirrors || mirrors.isEmpty) return Map.of(mirrorLatencyMs);
  _probingMirrors = true;
  // 本轮探针统一轮次时刻：streak 同轮去重靠它（见
  // recordRouteLatency），与加速探针同分钟撞车也只计一次。
  final roundAtMs = DateTime.now().millisecondsSinceEpoch;
  try {
    var next = 0;
    Future<void> worker() async {
      while (next < mirrors.length && !backgroundWorkPaused) {
        final m = mirrors[next++];
        final sw = Stopwatch()..start();
        HttpClient? client;
        try {
          client = HttpClient()
            ..connectionTimeout = const Duration(seconds: 4)
            ..userAgent = routeProbeUserAgent;
          final uri = Uri.parse(m.apply('https://github.com/favicon.ico'));
          final req = await client
              .getUrl(uri)
              .timeout(const Duration(seconds: 4));
          // Range 小样本：兼验 Range/206 支持，首字节供内容
          // 魔数校验（防广告页），正文最多读 32KB 测吞吐
          // 记入选线评分（首包快但正文滴漏的线不再排最前）。
          req.headers.set(
            HttpHeaders.rangeHeader,
            'bytes=0-${routeProbeSampleBytes - 1}',
          );
          final resp = await req.close().timeout(const Duration(seconds: 4));
          // 延迟只算到响应头（与旧口径一致）；吞吐单独从
          // 正文首读起算，不把建连/首包耗时摊进吞吐。
          final latencyMs = sw.elapsedMilliseconds;
          final head = <int>[];
          var sampleBytes = 0;
          final bodyWatch = Stopwatch()..start();
          try {
            await for (final chunk in resp.timeout(
              const Duration(seconds: 2),
            )) {
              if (head.length < 16) {
                head.addAll(chunk.take(16 - head.length));
              }
              sampleBytes += chunk.length;
              // 样本够量或正文已读 3 秒即停：滴漏线用已读
              // 字节/耗时同样算得出低吞吐，不陪等读满。
              if (sampleBytes >= routeProbeSampleBytes ||
                  bodyWatch.elapsed >= const Duration(seconds: 3)) {
                break;
              }
            }
          } catch (_) {}
          bodyWatch.stop();
          // 仅 200/206、非 text/html 且内容魔数对才算通
          // （见 isRouteProbeSuccess/isProbeFaviconContent）。
          final ok =
              isRouteProbeSuccess(
                resp.statusCode,
                resp.headers.contentType?.mimeType,
              ) &&
              isProbeFaviconContent(head);
          recordRouteLatency(m.id, ok ? latencyMs : -1, atMs: roundAtMs);
          if (ok) {
            recordRouteThroughput(
              m.id,
              routeSampleThroughputBps(
                bytes: sampleBytes > routeProbeSampleBytes
                    ? routeProbeSampleBytes
                    : sampleBytes,
                elapsed: bodyWatch.elapsed,
              ),
            );
          }
        } catch (_) {
          recordRouteLatency(m.id, -1, atMs: roundAtMs);
        } finally {
          client?.close(force: true);
        }
      }
    }

    await Future.wait([
      for (
        var i = 0;
        i <
            (duringDownload
                ? 2
                : unifiedProbeConcurrency.clamp(1, routeProbeConcurrency));
        i++
      )
        worker(),
    ]);
    return Map.of(mirrorLatencyMs);
  } finally {
    _probingMirrors = false;
  }
}

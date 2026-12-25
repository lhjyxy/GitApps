// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置 GitHub 镜像目录（下载 + 搜索共用优先级）。
/// 来源：后端 mirrors/list 探活、XIU2/UserScript 公益加速源清单、
/// gh-proxy 官方节点与近期公开实测清单交叉整理（2026-12-24）。
/// 公益镜像随时可能失效/限流：经近期实测存活的默认开启
/// （lhj 2026-12-25：尽量找全、全部默认开），已死/需注册
/// Key/未核实不安全的默认关闭，用户可自行开启/上移。
/// 只代理公开 URL，绝不带 Token/账号（见 api.dart 红线）。
library;

import 'dart:async';
import 'dart:io';

import 'l10n.dart';

import 'models.dart';

List<Mirror> get builtinMirrors => <Mirror>[
  Mirror(
    id: 'edgeone_gh_proxy_org',
    name: 'edgeone.gh-proxy.org',
    urlTemplate: 'https://edgeone.gh-proxy.org/{url}',
    region: tr('全球 EdgeOne', 'Global EdgeOne'),
    note: tr(
      '中国大陆适配较好；Release/Raw/API 均可尝试，近期实测靠前',
      'Mainland China adapts well; you can try Release/Raw/API, and the recent actual test is the best.',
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
      '主力镜像；Release/Raw/API，全球可用',
      'Main image; Release/Raw/API, available globally',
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
      '后端探活 ok；Release/Raw 主力备用',
      'Backend exploration is ok; Release/Raw main backup',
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'ghproxy_net',
    name: 'ghproxy.net',
    urlTemplate: 'https://ghproxy.net/{url}',
    region: tr('法国 / 欧洲', 'France / Europe'),
    note: tr(
      '欧洲适配；Release/Raw 可用，速度波动较大',
      'European adaptation; Release/Raw available, speed fluctuations are large',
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
    note: tr(
      '近期四项实测通过；Release 较快',
      'Four recent tests passed; Release is faster',
    ),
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
    defaultEnabled: false,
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
      '公益加速源；Release/Raw/搜索待实测',
      'Community acceleration source; Release/Raw/search to be tested',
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
      'GitHub API/search only, no IPA package download',
    ),
    supportsSearch: true,
    supportsDownload: false,
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'slink_ltd',
    name: 'slink.ltd',
    urlTemplate: 'https://slink.ltd/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('公益加速源；默认关闭', 'Community acceleration source; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_proxy_net',
    name: 'gh-proxy.net',
    urlTemplate: 'https://gh-proxy.net/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_proxy_ygxz',
    name: 'gh-proxy.ygxz.in',
    urlTemplate: 'https://gh-proxy.ygxz.in/{url}',
    region: tr('印度域名社区', 'Indian Domain Name Community'),
    note: tr('地区未核实；默认关闭', 'Region not verified; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_idayer',
    name: 'gh.idayer.com',
    urlTemplate: 'https://gh.idayer.com/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('曾 429 限流；默认关闭', '429 current limit; closed by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_jasonzeng',
    name: 'gh.jasonzeng.dev',
    urlTemplate: 'https://gh.jasonzeng.dev/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_xxooo',
    name: 'gh.xxooo.cf',
    urlTemplate: 'https://gh.xxooo.cf/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'down_npee',
    name: 'down.npee.cn',
    urlTemplate: 'https://down.npee.cn/?{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('查询串代理；默认关闭', 'Query string proxy; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_zwy',
    name: 'gh.zwy.one',
    urlTemplate: 'https://gh.zwy.one/{url}',
    region: tr('美国洛杉矶', 'Los Angeles, United States'),
    note: tr('曾实测速度优秀；默认关闭', 'Excellent measured speed; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'ghproxy_monkeyray',
    name: 'ghproxy.monkeyray.net',
    urlTemplate: 'https://ghproxy.monkeyray.net/{url}',
    region: tr('美国洛杉矶', 'Los Angeles, United States'),
    note: tr('社区备用；默认关闭', 'Community backup; off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'hub_gitmirror',
    name: 'hub.gitmirror.com',
    urlTemplate: 'https://hub.gitmirror.com/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('近期超时报告；默认关闭', 'Recent timeout reporting; turned off by default'),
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
      '多国 CDN；后端探活 down，默认关闭',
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
    note: tr('后端探活 down；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'ghps_cc',
    name: 'ghps.cc',
    urlTemplate: 'https://ghps.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('后端探活 down；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_99988866_xyz',
    name: 'gh.api.99988866.xyz',
    urlTemplate: 'https://gh.api.99988866.xyz/{url}',
    region: tr('美国 Cloudflare', 'US / Cloudflare'),
    note: tr('后端探活 down；默认关闭', 'Backend exploration down; disabled by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'ghproxy_com',
    name: 'ghproxy.com',
    urlTemplate: 'https://ghproxy.com/{url}',
    region: tr('韩国 / 全球', 'Korea / Global'),
    note: tr(
      '老牌域名，多次失效报告；默认关闭',
      'Old domain name, multiple invalidation reports; closed by default',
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_b52m',
    name: 'gh.b52m.cn',
    urlTemplate: 'https://gh.b52m.cn/{url}',
    region: tr('中国国内域名', 'China domestic domain name'),
    note: tr('近期失效报告；默认关闭', 'Recent failure reporting; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
  ),
  Mirror(
    id: 'github_akams',
    name: 'github.akams.cn',
    urlTemplate: 'https://github.akams.cn/{url}',
    region: tr('中国国内域名', 'China domestic domain name'),
    note: tr('近期 404 报告；默认关闭', 'Recent 404 reports; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'gh_con_sh',
    name: 'gh.con.sh',
    urlTemplate: 'https://gh.con.sh/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr('曾返回错误页；默认关闭', 'Returned an error page; turned off by default'),
    supportsSearch: true,
    supportsDownload: true,
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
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
    defaultEnabled: false,
  ),
  Mirror(
    id: 'githubproxy_cc',
    name: 'githubproxy.cc',
    urlTemplate: 'https://githubproxy.cc/{url}',
    region: tr('社区节点', 'Community node'),
    note: tr(
      '2026-12 五轮实测入选；Release/Raw 下载，API 未核实不作搜索',
      'Selected in Dec 2026 throughput tests; Release/Raw download, API unverified',
    ),
    supportsSearch: false,
    supportsDownload: true,
    defaultEnabled: true,
  ),
];

final defaultMirrorOrder = [for (final m in builtinMirrors) m.id];
final defaultMirrorDisabled = [
  for (final m in builtinMirrors)
    if (!m.defaultEnabled) m.id,
];

Mirror? mirrorById(String id) {
  for (final m in builtinMirrors) {
    if (m.id == id) return m;
  }
  return null;
}

/// 按用户顺序/启停解析镜像；[forSearch]/[forDownload] 过滤用途。
List<Mirror> resolveMirrors(
  List<String> order,
  List<String> disabled, {
  bool forSearch = false,
  bool forDownload = false,
}) {
  final off = disabled.toSet();
  final seen = <String>{};
  final out = <Mirror>[];
  for (final id in [...order, ...defaultMirrorOrder]) {
    if (!seen.add(id) || off.contains(id)) continue;
    final m = mirrorById(id);
    if (m == null) continue;
    if (forSearch && !m.supportsSearch) continue;
    if (forDownload && !m.supportsDownload) continue;
    out.add(m);
  }
  return out;
}

/// 线路连接延迟单一数据源（毫秒，lhj 定版）：镜像与加速
/// 线路（含直连/CDN/自填）共用这一张表，测速只写这里、
/// 选线只读这里。旧实现镜像表与加速表各一份、启动时同一
/// 旧值灌两表、测速只更新一表，合并落盘时旧值盖新值，
/// 选线长期用旧延迟。每次进软件后台静默测一轮，下载/搜索
/// 镜像按延迟从低到高自动排序；官方直连仍默认优先，镜像
/// 只作失败/零数据后的真切换线路。测不到的排最后，不删除、
/// 不冒充可用。结果由 state 持久化，下次进软件先用旧序。
final Map<String, int> routeLatencyMs = {};

/// 每条延迟的测得时刻（epoch 毫秒）：合并/恢复时新值优先，
/// 迟到的旧快照不得盖掉本轮新测值。
final Map<String, int> routeLatencyAtMs = {};

/// 旧名别名：与 [routeLatencyMs] 是同一张表（同一对象），
/// 不是第二份拷贝，写任一处另一处即时可见。
Map<String, int> get mirrorLatencyMs => routeLatencyMs;

/// 写入一条新测延迟并记时刻（测速统一走这里）。
void recordRouteLatency(String id, int ms, {int? atMs}) {
  routeLatencyMs[id] = ms;
  routeLatencyAtMs[id] = atMs ?? DateTime.now().millisecondsSinceEpoch;
}

/// 落盘格式：扁平 {id: 毫秒} 兼容旧版读取，另带 _at 时刻表；
/// 旧版读新文件会忽略 _at（非数字值），新版读旧文件无时刻。
Map<String, Object?> routeLatencyToJson() => {
  ...routeLatencyMs,
  if (routeLatencyAtMs.isNotEmpty) '_at': {...routeLatencyAtMs},
};

/// 从落盘恢复延迟：只接受时刻不旧于现有值的数据（无时刻的
/// 旧文件视为最旧，本轮已测新值不被启动恢复的旧值覆盖）。
void restoreRouteLatencyJson(Map<String, dynamic> json) {
  final atRaw = json['_at'];
  final at = atRaw is Map ? atRaw : const {};
  for (final e in json.entries) {
    if (e.key == '_at' || e.value is! num) continue;
    final incomingAt = at[e.key] is num ? (at[e.key] as num).toInt() : 0;
    final existingAt = routeLatencyAtMs[e.key] ?? -1;
    if (incomingAt < existingAt) continue;
    routeLatencyMs[e.key] = (e.value as num).toInt();
    if (incomingAt > 0) routeLatencyAtMs[e.key] = incomingAt;
  }
}

/// 按已测延迟稳定排序：已测通的低延迟在前，未测/测失败的
/// 保持原优先级顺序排在后面。
List<Mirror> sortMirrorsByLatency(List<Mirror> mirrors) {
  final indexed = mirrors.indexed.toList();
  indexed.sort((a, b) {
    final la = mirrorLatencyMs[a.$2.id];
    final lb = mirrorLatencyMs[b.$2.id];
    final ka = (la == null || la < 0) ? 1 << 30 : la;
    final kb = (lb == null || lb < 0) ? 1 << 30 : lb;
    final byLatency = ka.compareTo(kb);
    return byLatency != 0 ? byLatency : a.$1.compareTo(b.$1);
  });
  return [for (final e in indexed) e.$2];
}

/// 探针请求 UA：与 Api.userAgent 同值。api.dart 反向依赖
/// mirrors/accelerator，本文件直引 Api 会成循环依赖，故在此
/// 存同值常量供镜像/加速探针共用；升版本号改 Api.userAgent
/// 时须同步改这里（translate.dart 的 UA 同理）。
const routeProbeUserAgent = 'GitApps/1.5.1.4 (iOS)';

/// 探针判通判据（镜像/加速共用）：仅 HTTP 200/206 且响应
/// 不是 text/html 才算通。旧判据只排除 5xx，404/302 残留/
/// 200 的 HTML 错误页（WAF 拦截页、镜像落地页）都被当可用
/// 且因回得快排最前，下载真走时才逐线失败。
/// [contentType] 传 mimeType 或完整 Content-Type 均可。
bool isRouteProbeSuccess(int statusCode, String? contentType) {
  if (statusCode != 200 && statusCode != 206) return false;
  final mime = (contentType ?? '').split(';').first.trim().toLowerCase();
  return mime != 'text/html';
}

bool _probingMirrors = false;

/// 后台静默连接性测试：对已开启的下载镜像逐个发极小请求
/// （Range 0-0，只等响应头），6 路并发、单源 4 秒超时，
/// 不弹窗、不阻塞启动、不带 Token。返回本轮结果供持久化。
Future<Map<String, int>> probeMirrorLatency(List<Mirror> mirrors) async {
  if (_probingMirrors || mirrors.isEmpty) return Map.of(mirrorLatencyMs);
  _probingMirrors = true;
  try {
    var next = 0;
    Future<void> worker() async {
      while (next < mirrors.length) {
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
          req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
          final resp = await req.close().timeout(const Duration(seconds: 4));
          sw.stop();
          // 仅 200/206 且非 text/html 算通（见
          // isRouteProbeSuccess），其余判不可用排最后，
          // 不让拦截/错误页因回得快排最前。
          recordRouteLatency(
            m.id,
            isRouteProbeSuccess(
                  resp.statusCode,
                  resp.headers.contentType?.mimeType,
                )
                ? sw.elapsedMilliseconds
                : -1,
          );
          await resp.drain<void>().timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
        } catch (_) {
          recordRouteLatency(m.id, -1);
        } finally {
          client?.close(force: true);
        }
      }
    }

    await Future.wait([for (var i = 0; i < 6; i++) worker()]);
    return Map.of(mirrorLatencyMs);
  } finally {
    _probingMirrors = false;
  }
}

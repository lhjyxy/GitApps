// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 高校 github-release 定向镜像（命中才走，非通用池）。
///
/// 背景：TUNA/BFSU/NJU/USTC 等高校镜像站同步了一批热门仓库的
/// GitHub Release 附件（USTC 公开清单仅约 19 仓，NJU 含
/// bitwarden Android APK 等）。覆盖面窄、不是任意仓库的通用
/// 代理，所以只能「定向探测、命中才走」：下载前至多发 2 次
/// HEAD（TUNA+NJU），200 且大小与预期一致才把该 URL 交给
/// 下载层，未命中写负缓存，绝不拖慢通用镜像池主链路。
/// 免费、不用注册；只碰公开附件，永不带 Authorization 头。
///
/// 路径形态（LatestRelease 与展平两种）来自 2026-12-26 镜像
/// 调研报告，**未真机实测**；命中后下载层仍须核文件名 +
/// 大小/哈希，不符即回退通用池。华科/浙大/上交/CERNET
/// 实测后才加，本文件暂不收录。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:io';

/// GitHub Release 附件坐标（[parseGithubReleaseAsset] 的产物）。
typedef GithubReleaseAsset = ({
  String owner,
  String repo,
  String tag,
  String file,
});

/// 高校镜像候选（[universityReleaseCandidates] 的元素）。
typedef UniversityCandidate = ({String uni, String url});

/// 高校 github-release 镜像根（顺序即探测/回退优先级）。
///
/// TUNA、NJU 在前：探测只打这两家（见 [probeUniversityMirror]）；
/// BFSU、USTC 只进候选清单供下载层在已确认命中同仓时回退，
/// 不参与探测，避免 HEAD 次数膨胀。
const universityGithubReleaseBases = <({String uni, String base})>[
  (uni: 'tuna', base: 'https://mirrors.tuna.tsinghua.edu.cn/github-release'),
  (uni: 'nju', base: 'https://mirror.nju.edu.cn/github-release'),
  (uni: 'bfsu', base: 'https://mirrors.bfsu.edu.cn/github-release'),
  (uni: 'ustc', base: 'https://mirrors.ustc.edu.cn/github-release'),
];

/// 解析 GitHub Release 附件直链。
///
/// 只认 `https://github.com/{owner}/{repo}/releases/download/
/// {tag}/{file}` 一种形态，其余（其它主机、http、userinfo、
/// 非默认端口、段数不对、任一段为空）一律返回 null——高校
/// 定向只对公开 Release 附件成立，宁可漏判走通用池，不可
/// 把任意 URL 拼进高校镜像。query/fragment 不影响附件身份，
/// 忽略。tag/file 中的 %2F 等转义按段解码保留。
GithubReleaseAsset? parseGithubReleaseAsset(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  if (uri.scheme != 'https') return null;
  if (uri.host != 'github.com') return null;
  if (uri.userInfo.isNotEmpty || uri.hasPort) return null;
  final segments = uri.pathSegments;
  if (segments.length != 6) return null;
  if (segments[2] != 'releases' || segments[3] != 'download') return null;
  final owner = segments[0];
  final repo = segments[1];
  final tag = segments[4];
  final file = segments[5];
  if (owner.isEmpty || repo.isEmpty || tag.isEmpty || file.isEmpty) {
    return null;
  }
  // 解码后出现路径分隔/穿越字符说明原 URL 不是规整附件直链
  //（tag 含斜杠的 %2F 是合法形态，单独放行 tag）。
  for (final segment in [owner, repo, file]) {
    if (segment.contains('/') ||
        segment.contains(r'\') ||
        segment == '.' ||
        segment == '..') {
      return null;
    }
  }
  if (tag.contains(r'\') || tag == '.' || tag == '..') return null;
  return (owner: owner, repo: repo, tag: tag, file: file);
}

/// 构建高校镜像候选 URL 清单。
///
/// 每家两种路径形态（报告口径，未真机实测）：
/// - `LatestRelease` 形态：
///   `{base}/{owner}/{repo}/LatestRelease/{file}`，高校同步
///   的通常是「最新版」目录。注意它不带 tag：若目标 tag 不是
///   最新版，文件名/大小校验会挡下（同名附件跨版本大小多半
///   不同），下载层核哈希兜底。
/// - 展平形态：`{base}/{owner}/{repo}/{file}`。
///
/// 排序：先四家 LatestRelease（TUNA→NJU→BFSU→USTC），再四家
/// 展平。探测取前两家（TUNA+NJU 的 LatestRelease），其余仅
/// 供下载层回退参考。各段做 URL 转义。
List<UniversityCandidate> universityReleaseCandidates(
  GithubReleaseAsset asset,
) {
  final owner = Uri.encodeComponent(asset.owner);
  final repo = Uri.encodeComponent(asset.repo);
  final file = Uri.encodeComponent(asset.file);
  return <UniversityCandidate>[
    for (final mirror in universityGithubReleaseBases)
      (uni: mirror.uni, url: '${mirror.base}/$owner/$repo/LatestRelease/$file'),
    for (final mirror in universityGithubReleaseBases)
      (uni: mirror.uni, url: '${mirror.base}/$owner/$repo/$file'),
  ];
}

/// 高校定向负缓存（内存）：某附件探测未命中后一段时间内
/// 不再探测，避免每次下载都白发 2 次 HEAD。
///
/// key = `owner/repo/file`（owner/repo 大小写不敏感，file
/// 大小写敏感；不含 tag——LatestRelease 目录与 tag 无关，
/// 同名文件未命中对其它 tag 同样大概率未命中）。TTL 默认
/// 6 小时，容量上限 256，超限淘汰最旧条目。时钟可注入
/// 便于测试。只存内存，不落盘：进程重启后重新探测一次
/// 成本可忽略，也避免陈旧负缓存跨天挡住新同步的附件。
class UniversityNegativeCache {
  UniversityNegativeCache({
    this.ttl = const Duration(hours: 6),
    this.capacity = 256,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Duration ttl;
  final int capacity;
  final DateTime Function() _clock;

  /// key → 写入时刻（LinkedHashMap 保持插入序，淘汰取最旧）。
  final LinkedHashMap<String, DateTime> _entries =
      LinkedHashMap<String, DateTime>();

  static String keyOf(GithubReleaseAsset asset) =>
      '${asset.owner.toLowerCase()}/${asset.repo.toLowerCase()}/${asset.file}';

  int get length => _entries.length;

  /// 该附件是否在负缓存有效期内。过期条目顺手清掉。
  bool isNegative(GithubReleaseAsset asset) {
    final key = keyOf(asset);
    final markedAt = _entries[key];
    if (markedAt == null) return false;
    if (_clock().difference(markedAt) >= ttl) {
      _entries.remove(key);
      return false;
    }
    return true;
  }

  /// 记录一次未命中。重复记录刷新时刻并移到最新位置；
  /// 超容量淘汰最旧条目。
  void markNegative(GithubReleaseAsset asset) {
    final key = keyOf(asset);
    _entries.remove(key);
    _entries[key] = _clock();
    while (_entries.length > capacity) {
      _entries.remove(_entries.keys.first);
    }
  }

  void clear() => _entries.clear();
}

/// 探测高校镜像是否命中该附件，命中返回可下载 URL。
///
/// 纪律（报告口径）：
/// - 至多 HEAD 2 个候选：TUNA、NJU 的 LatestRelease 形态，
///   顺序探测，先命中先返回；
/// - 命中判据：HTTP 200，且 [expectedSize] > 0 时
///   content-length 必须与之完全一致（高校目录里可能是
///   另一版本同名文件，大小不符即不算命中）；[expectedSize]
///   为 0（未知大小）时只认 200，下载层核哈希兜底；
/// - 未命中（含全部异常）写 [cache] 负缓存并返回 null，
///   调用方照常走通用镜像池；负缓存有效期内直接返回 null，
///   零网络请求；
/// - 任何异常（DNS/连接/超时/工厂抛错）一律吞掉返回 null，
///   探测永不让下载失败；
/// - 永不带 Authorization 头（高校镜像只碰公开附件）。
///
/// [clientFactory] 注入时客户端归调用方所有，本函数不关闭；
/// 未注入时自建并在结束时关闭。[candidates] 仅供测试/高级
/// 调用方覆盖候选清单，仍只探测前两家不同高校的第一个候选。
Future<String?> probeUniversityMirror(
  GithubReleaseAsset asset, {
  required int expectedSize,
  HttpClient Function()? clientFactory,
  UniversityNegativeCache? cache,
  Duration timeout = const Duration(seconds: 3),
  List<UniversityCandidate>? candidates,
}) async {
  if (cache != null && cache.isNegative(asset)) return null;

  // 至多 2 次 HEAD：取前两家不同高校各自的第一个候选
  //（默认清单即 TUNA、NJU 的 LatestRelease 形态）。
  final probeTargets = <UniversityCandidate>[];
  final seenUnis = <String>{};
  for (final candidate in candidates ?? universityReleaseCandidates(asset)) {
    if (!seenUnis.add(candidate.uni)) continue;
    probeTargets.add(candidate);
    if (probeTargets.length >= 2) break;
  }

  HttpClient? client;
  final ownsClient = clientFactory == null;
  try {
    client = clientFactory?.call() ?? HttpClient();
    client.connectionTimeout = timeout;
    client.userAgent = 'GitApps (Android)';
    for (final target in probeTargets) {
      try {
        final request = await client
            .headUrl(Uri.parse(target.url))
            .timeout(timeout);
        // 不设置任何 Authorization 头；显式关掉自动凭据类行为
        // 无此 API，靠「从不写入」保证（测试断言请求头）。
        final response = await request.close().timeout(timeout);
        // HEAD 无 body，drain 释放连接；失败不影响判据。
        unawaited(response.drain<void>().catchError((Object _) {}));
        if (response.statusCode != HttpStatus.ok) continue;
        if (expectedSize > 0 && response.contentLength != expectedSize) {
          continue;
        }
        return target.url;
      } catch (_) {
        // 单家失败（超时/连接/解析）继续试下一家。
        continue;
      }
    }
  } catch (_) {
    // clientFactory 抛错等：探测整体放弃，返回 null。
  } finally {
    if (ownsClient) client?.close(force: true);
  }

  cache?.markNegative(asset);
  return null;
}

/// npmmirror 二进制镜像根。
///
/// npmmirror（淘宝 npm 镜像）定向同步了 electron、puppeteer、
/// sharp 等一批二进制包，可替代这部分 Release 下载。可选
/// 定向、**默认不接数据面**：只有调用方明确知道附件来自
/// 这些包时才用 [npmmirrorCandidate] 拼候选，且命中后仍须
/// 核文件名 + 大小/哈希。
const npmmirrorBase = 'https://npmmirror.com/mirrors';

/// npmmirror 已知二进制包名（报告点名项，非穷尽清单）。
const npmmirrorKnownBinaries = <String>[
  'electron',
  'puppeteer',
  'sharp',
  'node',
  'chromedriver',
  'geckodriver',
  'playwright',
  'cypress',
  'sentry-cli',
  'sqlite3',
];

/// 拼 npmmirror 定向候选 URL（纯函数，不发请求）。
///
/// [name] 为包名（如 `electron`），[relativePath] 为包内
/// 相对路径（如 `v31.0.0/electron-v31.0.0-linux-x64.zip`）。
/// 形态：`https://npmmirror.com/mirrors/{name}/{relativePath}`，
/// 未真机实测。包名/路径不合法（空、绝对路径、`..` 穿越、
/// 反斜杠）返回 null。是否在 [npmmirrorKnownBinaries] 内
/// 不做强制：清单非穷尽，调用方自行判断定向是否成立。
String? npmmirrorCandidate(String name, String relativePath) {
  final trimmedName = name.trim().toLowerCase();
  if (!RegExp(r'^[a-z0-9][a-z0-9._-]*$').hasMatch(trimmedName)) {
    return null;
  }
  final path = relativePath.trim();
  if (path.isEmpty || path.startsWith('/') || path.contains(r'\')) {
    return null;
  }
  final segments = path.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) return null;
  final encoded = segments.map(Uri.encodeComponent).join('/');
  return '$npmmirrorBase/$trimmedName/$encoded';
}

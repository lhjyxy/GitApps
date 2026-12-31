// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// F-Droid 双镜像与 entry.json + diff 增量目录（引擎层纯函数）。
///
/// 背景（2026-12-26 国内提速报告 A 级）：F-Droid 官方确认
/// 清华 TUNA、南大 NJU 两家镜像指纹一致，可默认内置双镜像；
/// 发现页借 F-Droid 的增量索引机制：先拉小入口 entry.json
/// （含当前索引时间戳与各历史时间戳的 diff 路径），本地已有
/// 索引时只拉对应 diff（约全量 1%，带 sha256 校验），
/// **绝不首启拉全量索引**——本地无索引时怎么办（延迟到用户
/// 进入发现页、限速后台拉等）由调用方决定，本文件只负责
/// 地址、解析与 diff 选择，不发请求、不落盘。
library;

/// F-Droid 清华 TUNA 镜像仓库根（默认第一顺位）。
const fdroidTunaRepo = 'https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo';

/// F-Droid 南大 NJU 镜像仓库根（默认第二顺位）。
const fdroidNjuRepo = 'https://mirror.nju.edu.cn/fdroid/repo';

/// F-Droid 双镜像仓库根，默认内置顺序 TUNA → NJU。
///
/// 调用方按此顺序尝试、失败切下一家；两家内容指纹一致，
/// 切换不影响索引校验。
const fdroidRepoMirrors = <String>[fdroidTunaRepo, fdroidNjuRepo];

/// 两家镜像的 entry.json 地址（顺序同 [fdroidRepoMirrors]）。
///
/// entry.json 是增量索引的小入口：先拉它拿到当前时间戳与
/// diff 清单，再决定拉 diff 还是（非首启时）拉全量。
List<String> fdroidEntryUrls() => <String>[
  for (final repo in fdroidRepoMirrors) '$repo/entry.json',
];

/// 某条 diff 在两家镜像上的完整地址（顺序同
/// [fdroidRepoMirrors]），供调用方顺序尝试、失败切家。
/// [diffPath] 为 [chooseFdroidDiff] 返回的相对路径。
List<String> fdroidDiffUrls(String diffPath) => <String>[
  for (final repo in fdroidRepoMirrors) '$repo/$diffPath',
];

/// F-Droid entry.json 解析结果。
///
/// [timestamp] 为当前索引时间戳（毫秒 epoch，F-Droid 口径）；
/// [diffs] 为「历史时间戳字符串 → diff 相对路径」
///（如 `"1700000000000" → "diff/1700000000000.json"`）；
/// [diffSha256] 为同一 key 的 diff 内容 SHA-256（小写
/// 64 位 hex，审计：解析不得丢弃，调用方拉 diff 后
/// 必须验哈希再应用，验不过换镜像/放弃增量）。
typedef FdroidEntry = ({
  int timestamp,
  Map<String, String> diffs,
  Map<String, String> diffSha256,
});

/// 容错解析 entry.json 已解码的 JSON 对象。
///
/// 期望结构：`{timestamp, version, diffs: {时间戳字符串:
/// "diff/时间戳.json"}}`。容错口径：
/// - [json] 不是 Map、或 timestamp 缺失/非正整数 → null；
/// - timestamp 接受 int、整数值 double、数字字符串；
/// - diffs 缺失或不是 Map → 视为空 diff 清单（entry 本身
///   仍有效，调用方走全量或放弃增量）；
/// - diff 值接受字符串路径，也接受 F-Droid 实际的
///   `{"name": "diff/<ts>.json", "sha256": "..."}` 对象
///   形态（name 进 diffs、sha256 进 diffSha256 保留
///   透出；sha256 格式畸形时不透出该校验值，调用方
///   按无校验值处理、不得当已校验应用）；
/// - 单条 diff 不合法（key 非数字时间戳、路径为空/绝对/
///   含 `..` 穿越/带 scheme）只跳过该条，不拖垮整份 entry；
/// - version 字段不校验（新版 entry 向后兼容读取）。
FdroidEntry? parseFdroidEntry(Object? json) {
  if (json is! Map) return null;
  final timestamp = _parseTimestamp(json['timestamp']);
  if (timestamp == null || timestamp <= 0) return null;

  final diffs = <String, String>{};
  final diffSha256 = <String, String>{};
  final rawDiffs = json['diffs'];
  if (rawDiffs is Map) {
    for (final entry in rawDiffs.entries) {
      final key = entry.key?.toString() ?? '';
      final keyTimestamp = _parseTimestamp(key);
      if (keyTimestamp == null || keyTimestamp <= 0) continue;
      final path = _parseDiffPath(entry.value);
      if (path == null) continue;
      final sha = _parseDiffSha256(entry.value);
      // key 统一成无前导零的十进制字符串，与本地时间戳
      // toString() 精确匹配（chooseFdroidDiff 按此查表）。
      diffs['$keyTimestamp'] = path;
      if (sha != null && sha.isNotEmpty) {
        diffSha256['$keyTimestamp'] = sha;
      }
    }
  }
  return (timestamp: timestamp, diffs: diffs, diffSha256: diffSha256);
}

/// 为本地索引选择增量 diff 路径。
///
/// 增量机制：entry.json 的 diffs 以「本地索引时间戳」为 key，
/// 对应 diff 把该版本索引增量更新到 entry 当前版本，体积
/// 约全量 1%。选择口径：
/// - [localTimestamp] 为 0（本地无索引）→ null：需要全量，
///   但绝不首启拉全量，何时拉由调用方决定；
/// - 本地已是当前版或比 entry 还新 → null（无需更新）；
/// - diffs 中有恰好匹配 [localTimestamp] 的条目 → 返回其
///   相对路径（拼镜像根用 [fdroidDiffUrls]）；
/// - 无恰好匹配（本地太旧、diff 已过期清理）→ null，
///   调用方决定拉全量或放弃本轮更新，不做多跳 diff 拼接。
String? chooseFdroidDiff(FdroidEntry entry, int localTimestamp) {
  if (localTimestamp <= 0) return null;
  if (localTimestamp >= entry.timestamp) return null;
  return entry.diffs['$localTimestamp'];
}

/// 选 diff 并带回其 sha256（无校验值时 sha256 为空串，
/// 调用方须明示无校验或放弃增量，不得当已校验应用）。
({String path, String sha256})? chooseFdroidDiffWithSha256(
  FdroidEntry entry,
  int localTimestamp,
) {
  final path = chooseFdroidDiff(entry, localTimestamp);
  if (path == null) return null;
  return (path: path, sha256: entry.diffSha256['$localTimestamp'] ?? '');
}

/// diff 对象形态的 sha256：字符串形态/缺失返回空串
/// （无校验值）；存在但非 64 位 hex 返回 null（畸形，
/// 不透出，调用方按无校验值处理）。
String? _parseDiffSha256(Object? value) {
  if (value is! Map) return '';
  final raw = value['sha256'];
  if (raw == null) return '';
  if (raw is! String) return null;
  final sha = raw.trim().toLowerCase();
  return RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ? sha : null;
}

int? _parseTimestamp(Object? value) {
  if (value is int) return value;
  if (value is double) {
    if (!value.isFinite || value != value.truncateToDouble()) return null;
    return value.toInt();
  }
  if (value is String) return int.tryParse(value.trim());
  return null;
}

String? _parseDiffPath(Object? value) {
  final String? raw;
  if (value is String) {
    raw = value;
  } else if (value is Map && value['name'] is String) {
    raw = value['name'] as String;
  } else {
    return null;
  }
  final path = raw.trim();
  if (path.isEmpty || path.startsWith('/') || path.contains(r'\')) {
    return null;
  }
  // 拒绝带 scheme 的绝对 URL 与穿越段：diff 路径只能是
  // 仓库根下的相对路径，拼镜像根时不能被带偏到站外。
  if (path.contains('://')) return null;
  final segments = path.split('/');
  if (segments.any((s) => s.isEmpty || s == '.' || s == '..')) return null;
  return path;
}

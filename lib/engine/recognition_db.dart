// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 内置本地识别库 v3：包名→GitHub owner/repo 精简表
/// （提炼来源与署名见 assets/recognition_db.txt 头）。
/// 判定顺序第 1 步：包名精确命中优先于一切屏蔽，
/// tier=auto 直接自动关联，tier=pending（同包名多仓
/// 冲突）待确认、签名指纹唯一对上才自动。关联只看
/// 包名，不看版本号。离线零外发。
library;

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;

import 'models.dart';

/// 本地库一条映射。
class RecognitionDbEntry {
  const RecognitionDbEntry({
    required this.packageName,
    required this.fullName,
    required this.tier,
    this.signers = const {},
  });

  final String packageName;

  /// owner/repo（小写）。
  final String fullName;

  /// auto=唯一命中直接自动关联；pending=冲突待确认。
  final String tier;

  /// 该仓库已知签名证书 SHA-256 指纹（无冒号大写），
  /// 仅 pending 条目保留，用于冲突时签名区分。
  final Set<String> signers;
}

/// 本地识别库：包名哈希索引，一次命中。
class RecognitionDb {
  const RecognitionDb(this.byPackage);

  static const empty = RecognitionDb({});

  /// 小写包名 → 映射条目（冲突多条）。
  final Map<String, List<RecognitionDbEntry>> byPackage;

  /// 收录开源包名数（副标题数字从实际条数生成）。
  int get packageCount => byPackage.length;

  int get repoCount =>
      byPackage.values.expand((e) => e).map((e) => e.fullName).toSet().length;

  bool get isEmpty => byPackage.isEmpty;

  List<RecognitionDbEntry> hits(String packageName) =>
      byPackage[packageName.toLowerCase()] ?? const [];

  bool hasHit(String packageName) => hits(packageName).isNotEmpty;
}

/// 解析 v3 精简表：每行「包名\t仓库\ttier\t指纹,指纹」，
/// # 为注释。兼容旧两列「包名 仓库」行（按 auto 处理，
/// 同包名多行降为 pending）。
RecognitionDb parseRecognitionDb(String text) {
  final out = <String, List<RecognitionDbEntry>>{};
  for (final line in text.split('\n')) {
    final t = line.trim();
    if (t.isEmpty || t.startsWith('#')) continue;
    final parts = t.contains('\t') ? t.split('\t') : t.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final pkg = parts[0].trim().toLowerCase();
    final full = parts[1].trim().toLowerCase();
    if (pkg.isEmpty || !full.contains('/')) continue;
    final tier = parts.length >= 3 && parts[2].trim() == 'pending'
        ? 'pending'
        : 'auto';
    final signers = parts.length >= 4
        ? parts[3]
              .split(',')
              .map((s) => s.trim().toUpperCase().replaceAll(':', ''))
              .where((s) => s.length == 64)
              .toSet()
        : const <String>{};
    final list = out.putIfAbsent(pkg, () => []);
    if (list.any((e) => e.fullName == full)) continue;
    list.add(
      RecognitionDbEntry(
        packageName: pkg,
        fullName: full,
        tier: tier,
        signers: signers,
      ),
    );
  }
  // 旧格式无 tier：同包名多仓一律降 pending 防误关联。
  for (final list in out.values) {
    if (list.length > 1 && list.every((e) => e.tier == 'auto')) {
      for (var i = 0; i < list.length; i++) {
        final e = list[i];
        list[i] = RecognitionDbEntry(
          packageName: e.packageName,
          fullName: e.fullName,
          tier: 'pending',
          signers: e.signers,
        );
      }
    }
  }
  return RecognitionDb(out);
}

/// 本地库判定结果：verdict 为 auto/pending/none。
class RecognitionDbVerdict {
  const RecognitionDbVerdict(this.verdict, this.candidates);

  final String verdict;
  final List<MatchCandidate> candidates;
}

MatchCandidate _candidate(RecognitionDbEntry e, double confidence) {
  final i = e.fullName.indexOf('/');
  return MatchCandidate(
    owner: e.fullName.substring(0, i),
    repo: e.fullName.substring(i + 1),
    confidence: confidence,
    source: 'localdb',
  );
}

/// 包名精确命中判定（不看版本号）：
/// auto 唯一命中直接自动；pending 冲突时已装签名指纹
/// 唯一对上某条才自动（指纹配包名，不单独自动），
/// 否则全部候选待确认让用户挑。
RecognitionDbVerdict recognitionDbVerdict(RecognitionDb db, InstalledApp app) {
  final hits = db.hits(app.packageName);
  if (hits.isEmpty) return const RecognitionDbVerdict('none', []);
  final auto = hits.where((e) => e.tier == 'auto').toList();
  if (auto.length == 1 && hits.length == 1) {
    return RecognitionDbVerdict('auto', [_candidate(auto.single, 0.95)]);
  }
  final installed = {
    for (final f in [app.signingFingerprint, ...app.signingFingerprints])
      f.trim().toUpperCase().replaceAll(':', ''),
  }..remove('');
  final signerMatched = hits
      .where((e) => e.signers.intersection(installed).isNotEmpty)
      .toList();
  if (signerMatched.length == 1) {
    return RecognitionDbVerdict('auto', [
      _candidate(signerMatched.single, 0.96),
      for (final e in hits)
        if (e != signerMatched.single) _candidate(e, 0.62),
    ]);
  }
  return RecognitionDbVerdict('pending', [
    for (final e in hits) _candidate(e, 0.62),
  ]);
}

/// 本地库候选（兼容旧调用）：判定候选列表。
List<MatchCandidate> recognitionDbCandidates(
  RecognitionDb db,
  InstalledApp app,
) => recognitionDbVerdict(db, app).candidates;

RecognitionDb? _cached;

/// 加载内置识别库（资产缺失/解析失败返回空表不阻断识别）。
/// 解析一次缓存，包名哈希索引查询 O(1)。
Future<RecognitionDb> loadRecognitionDb() async {
  if (_cached != null) return _cached!;
  try {
    final text = await rootBundle.loadString('assets/recognition_db.txt');
    // 解析放后台 isolate，资产懒加载不挡启动与 UI。
    final parsed = await compute(parseRecognitionDb, text);
    return _cached = parsed;
  } catch (_) {
    return _cached = RecognitionDb.empty;
  }
}

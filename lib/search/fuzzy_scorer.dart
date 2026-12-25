/// GitApps 模糊打分：子序列匹配 + 有界编辑距离容错 + 纠错提示。
///
/// 出处与借鉴边界（见 README §2/§4.2）：
/// - 子序列打分项（连续命中、词首/驼峰边界加分、间隔罚分）借鉴
///   junegunn/fzf（MIT）与 sahilm/fuzzy（MIT）的打分思想，自写简化版。
/// - 容错阈值分档（短词 0 / 中词 1 / 长词 2）借鉴 Typesense（GPL-3.0）
///   的阈值思想，只借鉴数字分档，不复制代码。
/// - 编辑距离定义（Damerau 相邻换位计 1）按 jamesturk/jellyfish（MIT）
///   的定义自写，带阈值 early-exit。
/// - 纠错用 wolfgarbe/SymSpell（MIT）的对称删除思想，自写实现。
/// - Fuse.js（Apache-2.0）/ fuse_dart（MIT，落码前复核）可直接依赖作
///   Bitap 替代实现；本文件接口预留替换点（见 README §4.3）。
///
/// 纯 Dart、无依赖。

library;

import 'dart:math' as math;

/// 子序列匹配结果。
class FuzzyMatch {
  /// 是否为子序列命中（query 的每个字符按序出现在 target 中）。
  final bool matched;

  /// 归一化分数，越大越好；未命中为负无穷量级（[double.negativeInfinity]）。
  final double score;

  /// 命中的字符位置（target 下标），供 UI 高亮；未命中为空。
  final List<int> positions;

  const FuzzyMatch(this.matched, this.score, this.positions);

  static const FuzzyMatch none = FuzzyMatch(false, double.negativeInfinity, []);
}

class FuzzyScorer {
  // 打分权重（量级借鉴 fzf v2 的相对关系，数值自定、可调）：
  static const double _scoreMatch = 16; // 每命中一字符
  static const double _bonusBoundary = 8; // 词首（分隔符后/串首）命中
  static const double _bonusCamel = 7; // 驼峰边界命中（小写→大写）
  static const double _bonusConsecutive = 5; // 与上一命中相邻
  static const double _bonusFirstChar = 4; // 首字符命中额外加分
  static const double _penaltyGapStart = -3; // 间隔开始罚
  static const double _penaltyGapExtend = -1; // 间隔每延长一字符罚

  const FuzzyScorer();

  static bool _isSeparator(String ch) =>
      ch == '-' || ch == '_' || ch == '/' || ch == '.' || ch == ' ';

  static bool _isUpper(String ch) =>
      ch.toUpperCase() == ch && ch.toLowerCase() != ch;

  static bool _isLower(String ch) =>
      ch.toLowerCase() == ch && ch.toUpperCase() != ch;

  /// 子序列打分：贪心前向匹配 + 回溯收紧（fzf v1 式两遍扫描思想）。
  /// 大小写不敏感匹配，大小写一致另给微加分。
  FuzzyMatch subsequence(String query, String target) {
    if (query.isEmpty) return const FuzzyMatch(true, 0, []);
    if (target.isEmpty) return FuzzyMatch.none;
    final q = query.toLowerCase();
    final t = target.toLowerCase();

    // 前向贪心：确认子序列并记录位置。
    final positions = <int>[];
    var qi = 0;
    for (var ti = 0; ti < t.length && qi < q.length; ti++) {
      if (t[ti] == q[qi]) {
        positions.add(ti);
        qi++;
      }
    }
    if (qi < q.length) return FuzzyMatch.none;

    // 回溯收紧：从末位向前把每个命中尽量右移，缩短跨度（连续性更好）。
    var limit = positions.last;
    for (var i = positions.length - 2; i >= 0; i--) {
      var p = limit - 1;
      while (p > positions[i] && t[p] != q[i]) {
        p--;
      }
      if (t[p] == q[i]) positions[i] = p;
      limit = positions[i];
    }

    var score = 0.0;
    for (var i = 0; i < positions.length; i++) {
      final pos = positions[i];
      score += _scoreMatch;
      if (target[pos] == query[i]) score += 1; // 大小写一致微加分
      if (i == 0) score += _bonusFirstChar;
      if (pos == 0 || _isSeparator(target[pos - 1])) {
        score += _bonusBoundary;
      } else if (_isLower(target[pos - 1]) && _isUpper(target[pos])) {
        score += _bonusCamel;
      }
      if (i > 0) {
        final gap = pos - positions[i - 1] - 1;
        if (gap == 0) {
          score += _bonusConsecutive;
        } else {
          score += _penaltyGapStart + _penaltyGapExtend * (gap - 1);
        }
      } else if (pos > 0) {
        // 首命中不在串首：按前导间隔轻罚。
        score += _penaltyGapExtend * pos;
      }
    }
    // 目标越短、命中越密，相对分越高：用长度做轻归一，避免长串占便宜。
    score -= math.log(target.length + 1);
    return FuzzyMatch(true, score, positions);
  }

  /// 容错阈值（Typesense 分档思想）：≤3 零容错，4–7 容 1 错，≥8 容 2 错。
  static int maxTyposFor(String term) {
    final len = term.length;
    if (len <= 3) return 0;
    if (len <= 7) return 1;
    return 2;
  }

  /// 有界 Damerau-Levenshtein 距离：超过 [maxDistance] 即提前返回
  /// `maxDistance + 1`（表示超限），避免全矩阵浪费。
  /// 相邻换位计 1（jellyfish 的 Damerau 定义）。
  static int boundedEditDistance(String a, String b, int maxDistance) {
    if (a == b) return 0;
    if ((a.length - b.length).abs() > maxDistance) return maxDistance + 1;
    if (a.isEmpty) return b.length;
    if (b.isEmpty) return a.length;

    // 三行滚动 DP（换位需要上上行）。
    var prevPrev = List<int>.filled(b.length + 1, 0);
    var prev = List<int>.generate(b.length + 1, (j) => j);
    var curr = List<int>.filled(b.length + 1, 0);

    for (var i = 1; i <= a.length; i++) {
      curr[0] = i;
      var rowMin = curr[0];
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        var best = math.min(
          math.min(prev[j] + 1, curr[j - 1] + 1), // 删除 / 插入
          prev[j - 1] + cost, // 替换 / 命中
        );
        if (i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1]) {
          best = math.min(best, prevPrev[j - 2] + 1); // 相邻换位
        }
        curr[j] = best;
        if (best < rowMin) rowMin = best;
      }
      if (rowMin > maxDistance) return maxDistance + 1; // early-exit
      final tmp = prevPrev;
      prevPrev = prev;
      prev = curr;
      curr = tmp;
    }
    final d = prev[b.length];
    return d > maxDistance ? maxDistance + 1 : d;
  }

  /// 查询词与候选词的容错判定：返回错字数（0=精确/前缀），超限返回 null。
  /// 前缀命中计 0 错（输入一半的场景），由调用方另给折扣分。
  static int? typoCount(String queryTerm, String candidateTerm) {
    final q = queryTerm.toLowerCase();
    final c = candidateTerm.toLowerCase();
    if (c == q || c.startsWith(q)) return 0;
    final maxTypos = maxTyposFor(q);
    if (maxTypos == 0) return null;
    final d = boundedEditDistance(q, c, maxTypos);
    return d <= maxTypos ? d : null;
  }
}

/// SymSpell 式纠错提示器（对称删除思想，wolfgarbe/SymSpell，MIT）。
///
/// 索引期只生成「删除字符」的变体；查询期对错词同样生成删除变体查表，
/// 两边在删除空间相遇即为候选，再用真实编辑距离复核排序。
/// 只给提示、不自动改查询（README §3.5）。
class TypoSuggester {
  final int maxEditDistance;
  final Map<String, int> _frequency; // 原词 -> 词频
  final Map<String, Set<String>> _deletes; // 删除变体 -> 原词集合

  TypoSuggester({this.maxEditDistance = 2}) : _frequency = {}, _deletes = {};

  /// 加入词表（本地索引词 + 内置技术词典词条）。[frequency] 越大越优先。
  void addTerm(String term, {int frequency = 1}) {
    final word = term.toLowerCase().trim();
    if (word.isEmpty) return;
    _frequency[word] = (_frequency[word] ?? 0) + frequency;
    for (final variant in _deleteVariants(word, maxEditDistance)) {
      (_deletes[variant] ??= {}).add(word);
    }
  }

  void addTerms(Iterable<String> terms, {int frequency = 1}) {
    for (final t in terms) {
      addTerm(t, frequency: frequency);
    }
  }

  int get vocabularySize => _frequency.length;

  /// 生成删除 1..[depth] 个字符的全部变体（去重）。
  static Set<String> _deleteVariants(String word, int depth) {
    var frontier = {word};
    final all = <String>{};
    for (var d = 0; d < depth; d++) {
      final next = <String>{};
      for (final w in frontier) {
        for (var i = 0; i < w.length; i++) {
          final variant = w.substring(0, i) + w.substring(i + 1);
          if (variant.isNotEmpty && all.add(variant)) next.add(variant);
        }
      }
      frontier = next;
      if (frontier.isEmpty) break;
    }
    return all;
  }

  /// 给错词找纠错候选，按（编辑距离升、词频降）排序，最多 [limit] 个。
  /// 词本身在词表中时返回空（无需纠错）。
  List<String> suggest(String term, {int limit = 3}) {
    final word = term.toLowerCase().trim();
    if (word.isEmpty || _frequency.containsKey(word)) return const [];
    final candidates = <String>{};
    // 错词自身及其删除变体，查「删除变体 -> 原词」与「原词」两张表。
    final probes = {word, ..._deleteVariants(word, maxEditDistance)};
    for (final probe in probes) {
      if (_frequency.containsKey(probe)) candidates.add(probe);
      final hits = _deletes[probe];
      if (hits != null) candidates.addAll(hits);
    }
    final scored = <(int, int, String)>[]; // (距离, -词频, 词)
    for (final cand in candidates) {
      if (cand == word) continue;
      final d = FuzzyScorer.boundedEditDistance(word, cand, maxEditDistance);
      if (d <= maxEditDistance) {
        scored.add((d, -(_frequency[cand] ?? 0), cand));
      }
    }
    scored.sort((a, b) {
      final byDist = a.$1.compareTo(b.$1);
      if (byDist != 0) return byDist;
      final byFreq = a.$2.compareTo(b.$2);
      if (byFreq != 0) return byFreq;
      return a.$3.compareTo(b.$3);
    });
    return scored.take(limit).map((e) => e.$3).toList();
  }
}

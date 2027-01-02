// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 渐进加载纯逻辑（1.8.0.17）：先到先显的合并规则、长标题
/// 缩字号判定、节流通知判定。纯函数可单测，不引新包。
library;

import 'models.dart';

/// 增量融合合并：已上屏条目顺序冻结（用户正看的首屏不跳动、
/// 不重排），同名条目只原地更新内容；新条目按本次融合序
/// 追加到已上屏之后。续载（offset>0）同样适用：已看部分
/// 不动，新页只追加，去重按 fullName 大小写。
List<Repo> mergeFrozenFirst(List<Repo> shown, List<Repo> incoming) {
  if (shown.isEmpty) {
    final seen = <String>{};
    return [
      for (final r in incoming)
        if (seen.add(r.fullName.toLowerCase())) r,
    ];
  }
  final incomingByKey = <String, Repo>{};
  for (final r in incoming) {
    incomingByKey.putIfAbsent(r.fullName.toLowerCase(), () => r);
  }
  final seen = <String>{};
  final out = <Repo>[];
  for (final r in shown) {
    final key = r.fullName.toLowerCase();
    if (!seen.add(key)) continue;
    final fresh = incomingByKey[key];
    // 内容未变复用旧对象（ValueKey 原地不重建）；变了原地
    // 换新对象，位置不动。
    out.add(fresh == null || r.sameContent(fresh) ? r : fresh);
  }
  for (final r in incoming) {
    if (seen.add(r.fullName.toLowerCase())) out.add(r);
  }
  return out;
}

/// 长标题缩字号（用户定版：缩字体保证显示完全、不省略）：
/// 按可用宽等比缩小，设可读下限 [minFontSize]；缩到下限
/// 仍放不下单行时返回下限并由 [titleNeedsWrap] 判定换行，
/// 绝不省略号截断。
double fittedTitleFontSize({
  required double textWidthAtBase,
  required double availableWidth,
  required double baseFontSize,
  required double minFontSize,
}) {
  if (textWidthAtBase <= 0 || availableWidth <= 0) return baseFontSize;
  if (textWidthAtBase <= availableWidth) return baseFontSize;
  final scaled = baseFontSize * availableWidth / textWidthAtBase;
  return scaled < minFontSize ? minFontSize : scaled;
}

/// 缩到下限仍超宽 → 必须换行（多行完整显示）。
bool titleNeedsWrap({
  required double textWidthAtBase,
  required double availableWidth,
  required double baseFontSize,
  required double minFontSize,
}) {
  if (textWidthAtBase <= 0 || availableWidth <= 0) return false;
  final widthAtMin = textWidthAtBase * minFontSize / baseFontSize;
  return widthAtMin > availableWidth;
}

/// 换行标题字号（1.8.0.19 浏览器长标题裁切根治）：缩到
/// 可读下限仍需换行时，按 maxLines 行总宽反推字号继续缩，
/// 保证完整显示不被定高容器裁掉中间行；地板 8.5 防不可读，
/// 词间断行损耗按 0.92 系数预留。单行能放下时不调用。
double wrappedTitleFontSize({
  required double textWidthAtBase,
  required double availableWidth,
  required double baseFontSize,
  required double minFontSize,
  required int maxLines,
}) {
  if (textWidthAtBase <= 0 || availableWidth <= 0 || maxLines <= 0) {
    return minFontSize;
  }
  final fitted =
      availableWidth * maxLines * 0.92 * baseFontSize / textWidthAtBase;
  if (fitted >= minFontSize) return minFontSize;
  return fitted < 8.5 ? 8.5 : fitted;
}

/// 节流通知判定：距上次通知不足 [interval] 且非终局时不通知
/// （更新检查逐个完成不全页重建风暴）；终局恒通知。
bool shouldNotifyThrottled({
  required DateTime? lastNotifiedAt,
  required DateTime now,
  required Duration interval,
  bool isFinal = false,
}) {
  if (isFinal || lastNotifiedAt == null) return true;
  return now.difference(lastNotifiedAt) >= interval;
}

/// 核实并发上限（结构性提速）：「有安装包」核实只并发核
/// 可见区附近条目，上限 6 路（1.8.0.24：3 路核 100 条
/// 太久，可见数长时间停在已确认的几条），不整表齐发。
const installerVerifyConcurrency = 12;

/// 更新检查增量通知节流间隔。
const updateCheckNotifyInterval = Duration(milliseconds: 800);

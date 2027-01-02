// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 纯显示判断（测试友好化拆出，1.8.0.23）：不依赖
/// BuildContext/MediaQuery，输入明确可直接断言边界。
/// Widget 层只负责取尺寸/文案后调用这里，行为不变。
library;

/// 版本号显示精简（仅显示层，判定逻辑不变）：只留数字
/// 点分段，如 v2.5.5-beta+abc123 → 2.5.5；无数字段原样。
String displayVersion(String raw) {
  final m = RegExp(r'\d+(?:\.\d+)+|\d+').firstMatch(raw);
  return m?.group(0) ?? raw;
}

/// 横屏两页判定（全界面统一口径）：宽>高且宽≥700 才分
/// 两页；竖屏/窄横屏保持单页原样，不挤压内容。
bool isLandscapeTwoPane({required double width, required double height}) =>
    width > height && width >= 700;

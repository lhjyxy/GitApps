// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 诊断与系统降级纯逻辑：最近错误环形记录（诊断页可查）、
/// 玻璃有效档计算。无界面依赖，可单测。
library;

/// 最近错误记录：全局错误兜底写入，诊断页只读展示。
/// 只记时间/来源/摘要，不记令牌密码等敏感内容；封顶 30 条。
class AppErrorLog {
  AppErrorLog._();
  static final AppErrorLog instance = AppErrorLog._();

  static const maxEntries = 30;
  final List<({int atMs, String source, String message})> _entries = [];

  List<({int atMs, String source, String message})> get entries =>
      List.unmodifiable(_entries.reversed);

  void record(String source, Object error) {
    var message = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (message.length > 300) message = '${message.substring(0, 300)}…';
    _entries.add((
      atMs: DateTime.now().millisecondsSinceEpoch,
      source: source,
      message: message,
    ));
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
  }

  void clear() => _entries.clear();
}

/// 系统状态（原生 powerState/accessibilitySettings 合并口径）。
typedef SystemDegradeState = ({
  String thermalState,
  bool lowPowerMode,
  bool reduceTransparency,
  bool reduceMotion,
});

const SystemDegradeState nominalSystemState = (
  thermalState: 'nominal',
  lowPowerMode: false,
  reduceTransparency: false,
  reduceMotion: false,
);

/// 有效玻璃档 = min(用户档, 系统上限)，不改写用户设置：
/// 减透明或发热 critical → 关（0）；serious 或低电量 → 降到
/// 标准（1）；其余不限制。系统恢复后自动升回用户档。
int effectiveGlassTier(int userTier, SystemDegradeState system) {
  final user = userTier.clamp(0, 3);
  if (system.reduceTransparency || system.thermalState == 'critical') {
    return 0;
  }
  if (system.thermalState == 'serious' || system.lowPowerMode) {
    return user > 1 ? 1 : user;
  }
  return user;
}

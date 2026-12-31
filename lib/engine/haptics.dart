/// Windows 无振动马达：安卓振动功能已删除，保留空实现兼容调用点。
enum HapticKind { tap, switchToggle, downloadDone, installSuccess, failure }
class HapticsService {
  HapticsService._();
  static final HapticsService instance = HapticsService._();
  bool enabled = false;
  int intensity = 2;
  bool get effectiveEnabled => false;
  Future<void> init() async {}
  void configure({required bool enabled, required int intensity, required bool explicit}) {}
  void play(HapticKind kind) {}
}
bool hapticsEffective({required bool enabled, required bool explicit, required bool? hasVibrator, required bool? hasAmplitudeControl}) => false;

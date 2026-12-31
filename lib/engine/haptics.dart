// GitApps · 作者 lhjyxy99（雪鉴憬潜）· github.com/lhjyxy
/// 全界面操作振动反馈分级：点击/切换/下载完成/安装成功/
/// 失败。原生检测马达（hasVibrator/hasAmplitudeControl）：
/// 线性马达（有振幅控制）默认开；转子/无振幅控制默认
/// 关闭，用户在设置显式打开才振。强度 1轻/2中/3强。
library;

import 'package:flutter/services.dart';

import 'platform.dart';

enum HapticKind { tap, switchToggle, downloadDone, installSuccess, failure }

class HapticsService {
  HapticsService._();
  static final HapticsService instance = HapticsService._();

  bool enabled = true;
  int intensity = 2; // 1轻 2中 3强
  bool explicit = false; // 用户显式开关过
  bool? hasVibrator;
  bool? hasAmplitudeControl;
  bool _motorChecked = false;

  /// 生效判定（纯逻辑可单测）：无马达不振；无振幅控制
  /// （转子）未显式打开默认关；检测未完成先按开关走。
  bool get effectiveEnabled => hapticsEffective(
    enabled: enabled,
    explicit: explicit,
    hasVibrator: hasVibrator,
    hasAmplitudeControl: hasAmplitudeControl,
  );

  void configure({
    required bool enabled,
    required int intensity,
    required bool explicit,
  }) {
    this.enabled = enabled;
    this.intensity = intensity.clamp(1, 3);
    this.explicit = explicit;
    if (!_motorChecked) {
      _motorChecked = true;
      refreshMotor();
    }
  }

  Future<void> refreshMotor() async {
    final info = await PlatformBridge.instance.vibratorInfo();
    hasVibrator = info.$1;
    hasAmplitudeControl = info.$2;
  }

  void play(HapticKind kind) {
    if (!effectiveEnabled) return;
    PlatformBridge.instance.vibrate(kind.name, intensity).then((ok) {
      if (!ok) {
        // 原生通道不可用时退 Flutter 内置触感分级。
        switch (kind) {
          case HapticKind.tap:
            HapticFeedback.selectionClick();
          case HapticKind.switchToggle:
            HapticFeedback.lightImpact();
          case HapticKind.downloadDone:
            HapticFeedback.mediumImpact();
          case HapticKind.installSuccess:
            HapticFeedback.heavyImpact();
          case HapticKind.failure:
            HapticFeedback.vibrate();
        }
      }
    });
  }
}

/// 生效判定纯函数：转子/无振幅控制默认关闭。
bool hapticsEffective({
  required bool enabled,
  required bool explicit,
  required bool? hasVibrator,
  required bool? hasAmplitudeControl,
}) {
  if (!enabled) return false;
  if (hasVibrator == false) return false;
  if (hasAmplitudeControl == false && !explicit) return false;
  return true;
}
